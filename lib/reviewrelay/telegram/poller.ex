defmodule ReviewRelay.Telegram.Poller do
  @moduledoc """
  Long-polling loop of one Telegram bot of one tenant (port of `runTelegramLoop` in src/worker.ts).

  One GenServer per `{tenant_id, bot_id}` under `ReviewRelay.Telegram.BotSupervisor`, registered in `ReviewRelay.Registry`
  as `{:telegram_poller, tenant_id, bot_id}`. Updates of a bot are handled strictly one after another.

  * Every iteration re-checks that tenant and bot are enabled; otherwise the process stops (`:transient`, so it is
    not restarted).
  * A new token (replaced in the web UI, possibly another bot account) redoes the setup: `deleteWebhook` and the
    command menu.
  * The offset is committed **before** an update is handled (at-most-once): a failing update must not be retried
    every few seconds forever, re-running side effects such as publishing.
  * API errors are stored as `last_error` (friendly text) and retried after 5 s.

  Options: `:poll_timeout` (seconds, default 30), `:retry_ms` (default 5000), `:callers` (test processes that own
  sandbox connections and HTTP stubs).
  """

  use GenServer, restart: :transient
  require Logger

  alias ReviewRelay.Notifications.{Data, Feedback, TelegramBot}
  alias ReviewRelay.Telegram.{Access, API, Debug, Handler}

  def child_spec({tenant_id, bot_id, opts}) do
    %{
      id: {__MODULE__, tenant_id, bot_id},
      start: {__MODULE__, :start_link, [{tenant_id, bot_id, opts}]},
      restart: :transient
    }
  end

  def start_link({tenant_id, bot_id, opts}),
    do: GenServer.start_link(__MODULE__, {tenant_id, bot_id, opts}, name: via(tenant_id, bot_id))

  @doc "Registry name of a poller."
  def via(tenant_id, bot_id), do: {:via, Registry, {ReviewRelay.Registry, {:telegram_poller, tenant_id, bot_id}}}

  @impl true
  def init({tenant_id, bot_id, opts}) do
    if callers = opts[:callers], do: Process.put(:"$callers", List.wrap(callers))
    send(self(), :poll)

    {:ok,
     %{
       tenant_id: tenant_id,
       bot_id: bot_id,
       poll_timeout: Keyword.get(opts, :poll_timeout, 30),
       retry_ms: Keyword.get(opts, :retry_ms, 5000),
       token_seen: nil,
       webhook_cleared: false,
       menu_configured: false
     }}
  end

  @impl true
  def handle_info(:poll, state) do
    case check(state) do
      :stop ->
        {:stop, :normal, state}

      :retry ->
        Process.send_after(self(), :poll, state.retry_ms)
        {:noreply, state}

      bot ->
        {:noreply, iterate(bot, state)}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  # Tenant or bot disabled/deleted → stop; a failing lookup is retried (the loop must not die on a DB hiccup).
  defp check(state) do
    with %{} <- ReviewRelay.Tenants.enabled(state.tenant_id),
         %TelegramBot{enabled: true} = bot <- Data.get(TelegramBot, state.tenant_id, state.bot_id) do
      bot
    else
      _ -> :stop
    end
  rescue
    error ->
      Logger.error(
        "[worker:#{state.tenant_id}] Telegram bot lookup #{state.bot_id} failed: #{Exception.message(error)}"
      )

      :retry
  end

  defp iterate(bot, state) do
    state =
      if bot.token_encrypted != state.token_seen,
        do: %{state | token_seen: bot.token_encrypted, webhook_cleared: false, menu_configured: false},
        else: state

    case poll_once(bot, state) do
      {:ok, state} ->
        send(self(), :poll)
        state

      {:error, error, state} ->
        store_error(state, bot, error)
        Process.send_after(self(), :poll, state.retry_ms)
        state
    end
  end

  defp poll_once(bot, state) do
    with {:ok, state} <- clear_webhook(bot, state),
         state = configure_menu(bot, state),
         {:ok, updates} <- API.get_updates(state.tenant_id, bot, bot.update_offset || 0, state.poll_timeout) do
      handle_updates(bot, updates, state)
      {:ok, state}
    else
      {:error, error} -> {:error, error, state}
    end
  rescue
    error -> {:error, error, state}
  end

  defp clear_webhook(_bot, %{webhook_cleared: true} = state), do: {:ok, state}

  defp clear_webhook(bot, state) do
    with {:ok, _} <- API.delete_webhook(state.tenant_id, bot) do
      Data.update!(state.tenant_id, bot, %{webhook_configured_at: nil, last_error: nil})
      Logger.info("[worker:#{state.tenant_id}] Telegram long polling active for #{bot_label(bot)}")
      {:ok, %{state | webhook_cleared: true}}
    end
  end

  defp configure_menu(_bot, %{menu_configured: true} = state), do: state

  defp configure_menu(bot, state) do
    case API.configure_commands(state.tenant_id, bot) do
      :ok -> :ok
      _ -> Logger.warning("[worker:#{state.tenant_id}] Telegram command menu setup failed for #{bot_label(bot)}")
    end

    %{state | menu_configured: true}
  end

  defp handle_updates(bot, [], state) do
    Data.update!(state.tenant_id, Data.reload(state.tenant_id, bot), %{polling_last_ok_at: Data.now(), last_error: nil})
  end

  defp handle_updates(bot, updates, state) do
    Enum.reduce(updates, bot.update_offset || 0, fn update, next_offset ->
      update_id = update["update_id"]

      if is_integer(update_id) and update_id >= next_offset do
        next_offset = update_id + 1

        Data.update!(state.tenant_id, Data.reload(state.tenant_id, bot), %{
          update_offset: next_offset,
          polling_last_ok_at: Data.now(),
          last_error: nil
        })

        handle_update(state.tenant_id, Data.reload(state.tenant_id, bot), update)
        next_offset
      else
        next_offset
      end
    end)
  end

  @doc "Authorizes and handles one update (rejections answer \"Nicht berechtigt\" and are audited)."
  def handle_update(tenant_id, bot, update) do
    case Access.authorize_update(tenant_id, bot.id, update) do
      %{allowed: false, reason: reason} ->
        reject(tenant_id, bot, update, reason || "Diese Aktion ist nicht erlaubt.")

      %{allowed: true} ->
        unless Debug.handle(tenant_id, bot, update), do: Handler.process(tenant_id, bot, update)
    end

    :ok
  rescue
    error ->
      Logger.error("[worker:#{tenant_id}] Telegram update #{update["update_id"]} failed: #{Exception.message(error)}")

      if callback_id = get_in(update, ["callback_query", "id"]),
        do: API.answer_callback(tenant_id, bot, callback_id, "Aktion fehlgeschlagen")

      :error
  end

  defp reject(tenant_id, bot, update, reason) do
    callback = update["callback_query"]
    chat_id = Access.chat_id(update)

    if callback && callback["id"], do: API.answer_callback(tenant_id, bot, callback["id"], "Nicht berechtigt")

    if chat_id != "",
      do: API.send_message(tenant_id, bot, chat_id, "<b>Aktion nicht erlaubt</b>\n#{API.escape(reason)}")

    from_id = get_in(update, ["callback_query", "from", "id"]) || get_in(update, ["message", "from", "id"])

    ReviewRelay.Audit.log(
      tenant_id,
      "telegram.authorization_denied",
      [
        entity_type: "telegram_bot",
        entity_id: bot.id,
        detail: %{
          chatId: if(chat_id == "", do: nil, else: chat_id),
          reason: reason,
          callbackData: callback && callback["data"]
        }
      ] ++ ReviewRelay.Telegram.Authorization.audit_identity(tenant_id, from_id && to_string(from_id))
    )
  end

  defp store_error(state, bot, error) do
    text = error |> Handler.telegram_error() |> Feedback.text(:telegram)

    Logger.error(
      "[worker:#{state.tenant_id}] Telegram poll failed for #{bot_label(bot)}: #{Feedback.raw_message(error) |> String.slice(0, 300)}"
    )

    Data.update!(state.tenant_id, Data.reload(state.tenant_id, bot), %{last_error: text})
  rescue
    db_error ->
      Logger.error(
        "[worker:#{state.tenant_id}] storing the Telegram error status failed: #{Exception.message(db_error)}"
      )
  end

  defp bot_label(bot), do: if(bot.username, do: "@#{bot.username}", else: bot.name)
end
