defmodule ReviewRelay.Notifications.TelegramDelivery do
  @moduledoc """
  Personal Telegram notifications (port of src/lib/telegram-notifications.ts): direct messages to
  `users.telegram_user_id`. Bot choice: the bot of the app's target → the default target's bot → any enabled bot.
  Hourly budget per user like Web Push (`Notifications.Throttle`): hints and reports beyond it are skipped and
  replaced by one summary message.
  """

  require Ash.Query

  alias ReviewRelay.Notifications.{
    Data,
    Feedback,
    Mailer,
    Notification,
    Preferences,
    SalesLink,
    TelegramBot,
    TelegramTarget,
    Throttle,
    UserLocale
  }

  alias ReviewRelay.Telegram.API

  @doc "Sends pending personal Telegram notifications. Returns `%{sent, failed, skipped, deferred}`."
  def process_pending(tenant_id, limit \\ 30) do
    Notification
    |> Ash.Query.filter(telegram_status == "pending")
    |> Ash.Query.sort(created_at: :asc)
    |> Ash.Query.limit(limit * 10)
    |> Ash.read!(Data.opts(tenant_id))
    |> Enum.reduce_while(%{sent: 0, failed: 0, skipped: 0, deferred: 0, throttled: %{}}, fn row, acc ->
      if acc.sent + acc.failed >= limit, do: {:halt, acc}, else: {:cont, deliver(tenant_id, row, acc)}
    end)
    |> then(fn result ->
      send_summaries(tenant_id, result.throttled)
      Map.delete(result, :throttled)
    end)
  end

  # One summary message per user whose first budget skips of the hour happened in this pass.
  defp send_summaries(tenant_id, throttled) do
    now = DateTime.utc_now()

    Enum.each(throttled, fn {user_id, ids} ->
      with true <- Throttle.first_skips?(tenant_id, user_id, "telegram", ids, now),
           %{telegram_user_id: chat} when chat not in [nil, ""] <- Data.user(tenant_id, user_id),
           %{} = bot <- bot_for(tenant_id, nil) do
        {title, body} = Throttle.summary(length(ids), UserLocale.get(tenant_id, user_id))
        text = "<b>#{API.escape(title)}</b>\n\n#{API.escape(body)}"
        _ = API.send_message(tenant_id, bot, to_string(chat), text)
      end
    end)
  end

  defp deliver(tenant_id, row, acc) do
    user = Data.user(tenant_id, row.user_id)
    ctx = user && Preferences.load(tenant_id, user.id)

    cond do
      user == nil or not user.enabled or user.telegram_user_id in [nil, ""] or
          not Preferences.channel_enabled?(ctx, row.type, "telegram") ->
        Data.update!(tenant_id, row, %{telegram_status: "skipped", telegram_error: nil})
        %{acc | skipped: acc.skipped + 1}

      Preferences.quiet_hours_block?(ctx.prefs, row.type) ->
        %{acc | deferred: acc.deferred + 1}

      Throttle.over_budget?(tenant_id, user.id, "telegram", row.type) ->
        Throttle.skip(tenant_id, row, "telegram")
        throttled = Map.update(acc.throttled, user.id, [row.id], &[row.id | &1])
        %{acc | skipped: acc.skipped + 1, throttled: throttled}

      true ->
        case bot_for(tenant_id, row.app_id) do
          nil ->
            Data.update!(tenant_id, row, %{
              telegram_status: "error",
              telegram_error: "Kein aktiver Telegram-Bot für persönliche Benachrichtigungen verfügbar."
            })

            %{acc | failed: acc.failed + 1}

          bot ->
            send_dm(tenant_id, bot, user, row, acc)
        end
    end
  end

  defp send_dm(tenant_id, bot, user, row, acc) do
    {body, url} =
      case SalesLink.split(row.type, row.body) do
        {text, path} when is_binary(path) -> {text, Mailer.app_url(tenant_id, path)}
        _ -> {row.body, row.review_id && Mailer.review_url(tenant_id, row.review_id)}
      end

    text =
      [
        "<b>#{API.escape(row.title)}</b>",
        API.escape(body),
        url && ~s(<a href="#{API.escape(url)}">ReviewRelay öffnen</a>)
      ]
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.join("\n\n")

    case API.send_message(tenant_id, bot, to_string(user.telegram_user_id), text) do
      {:ok, _} ->
        Data.update!(tenant_id, row, %{telegram_status: "sent", telegram_error: nil, telegram_sent_at: Data.now()})
        %{acc | sent: acc.sent + 1}

      {:error, error} ->
        Data.update!(tenant_id, row, %{
          telegram_status: "error",
          telegram_error:
            error |> ReviewRelay.Telegram.Handler.telegram_error() |> Feedback.text(:telegram) |> String.slice(0, 1000)
        })

        %{acc | failed: acc.failed + 1}
    end
  end

  @doc "Bot for personal notifications of an app (see moduledoc)."
  def bot_for(tenant_id, app_id) do
    app_bot(tenant_id, app_id) || default_bot(tenant_id) ||
      TelegramBot |> Ash.Query.filter(enabled == true) |> Ash.Query.limit(1) |> Ash.read_one!(Data.opts(tenant_id))
  end

  defp app_bot(tenant_id, app_id) do
    with %{telegram_target_id: target_id} when is_binary(target_id) <- Data.app(tenant_id, app_id),
         %{enabled: true, bot_id: bot_id} <- Data.get(TelegramTarget, tenant_id, target_id),
         %{enabled: true} = bot <- Data.get(TelegramBot, tenant_id, bot_id) do
      bot
    else
      _ -> nil
    end
  end

  defp default_bot(tenant_id) do
    with %{bot_id: bot_id} <-
           TelegramTarget
           |> Ash.Query.filter(is_default == true and enabled == true)
           |> Ash.Query.limit(1)
           |> Ash.read_one!(Data.opts(tenant_id)),
         %{enabled: true} = bot <- Data.get(TelegramBot, tenant_id, bot_id) do
      bot
    else
      _ -> nil
    end
  end
end
