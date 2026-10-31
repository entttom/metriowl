defmodule ReviewRelay.Telegram.Handler do
  @moduledoc """
  Handling of one authorized Telegram update (port of `processTelegramUpdate` in src/lib/review-service.ts):
  commands, inline-button callbacks and text replies to bot messages. Menus live in
  `ReviewRelay.Telegram.HandlerMenus`, draft and publish actions in `ReviewRelay.Telegram.HandlerDrafts`.

  Bot API failures inside an action raise `ReviewRelay.Telegram.Handler.ActionError`; the callback handler answers
  "Aktion fehlgeschlagen – Details im Chat" and explains the problem in the chat (as the Node.js version did).
  """

  require Logger
  alias ReviewRelay.Notifications.{Data, Feedback}
  alias ReviewRelay.Telegram.{API, HandlerDrafts, HandlerMenus, ReviewMessages}
  import ReviewRelay.Telegram.ReviewMessages, only: [t: 3]

  defmodule ActionError do
    @moduledoc "A failed step of a Telegram action (carries the error term)."
    defexception [:error, :context]

    @impl true
    def message(%{error: error}), do: ReviewRelay.Notifications.Feedback.raw_message(error)
  end

  @doc "Raises `ActionError` unless the result is `{:ok, value}`; returns the value."
  def ok!({:ok, value}, _context), do: value
  def ok!(:ok, _context), do: :ok
  def ok!({:error, error}, context), do: raise(ActionError, error: error, context: context)
  def ok!(other, context), do: raise(ActionError, error: other, context: context)

  @doc "sendMessage that raises on failure."
  def send!(ctx, chat_id, text, markup \\ nil),
    do: ok!(API.send_message(ctx.tenant_id, ctx.bot, chat_id, text, markup), :telegram)

  @doc "editMessageText that raises on failure."
  def edit!(ctx, chat_id, message_id, text, markup \\ nil),
    do: ok!(API.edit_message(ctx.tenant_id, ctx.bot, chat_id, message_id, text, markup), :telegram)

  @doc "answerCallbackQuery (failures are ignored)."
  def answer(ctx, callback, text \\ nil) do
    _ = API.answer_callback(ctx.tenant_id, ctx.bot, callback["id"], text)
    :ok
  end

  @doc "German friendly text of an error: \"message\\ndetail\" for chat messages."
  def friendly_lines(error, context) do
    %{message: message, detail: detail} = Feedback.friendly(unwrap(error), context)
    message_text = API.escape(ReviewRelay.UserError.localized(message, "de"))
    if detail, do: message_text <> "\n" <> API.escape(ReviewRelay.UserError.localized(detail, "de")), else: message_text
  end

  defp unwrap(%ActionError{error: error, context: :telegram}), do: telegram_error(error)
  defp unwrap(%ActionError{error: error}), do: error
  defp unwrap(error), do: error

  @doc """
  Telegram API errors arrive as `%ReviewRelay.UserError{}` holding Telegram's own (sanitized) description; they are
  classified like the raw error message in the Node.js version instead of being shown verbatim.
  """
  def telegram_error(%ReviewRelay.UserError{de: de}), do: de
  def telegram_error(error), do: error

  @doc "Target/allowed-user check for a chat (`telegramActorAllowed`)."
  def actor_allowed?(tenant_id, bot_id, chat_id, user_id) do
    case user_id && ReviewMessages.target_for_chat(tenant_id, bot_id, chat_id) do
      %{enabled: true} = target ->
        ids = ReviewRelay.Telegram.Access.allowed_ids(target.allowed_user_ids)
        ids == [] or to_string(user_id) in ids

      _ ->
        false
    end
  end

  # ------------------------------------------------------------------------------------------- entry point

  @doc "Handles one update for a bot of a tenant."
  def process(tenant_id, bot, %{"callback_query" => callback}) when is_map(callback) do
    data = to_string(callback["data"] || "")
    chat_id = callback |> get_in(["message", "chat", "id"]) |> to_string()
    message_id = callback |> get_in(["message", "message_id"]) |> to_int()
    from = callback["from"] || %{}
    de = ReviewMessages.german?(from)
    target = ReviewMessages.target_for_chat(tenant_id, bot.id, chat_id)

    ctx = %{
      tenant_id: tenant_id,
      bot: bot,
      chat_id: chat_id,
      message_id: message_id,
      callback: callback,
      from: from,
      de: de,
      target: target,
      telegram_user_id: from["id"]
    }

    allowed = target != nil and actor_allowed?(tenant_id, bot.id, chat_id, from["id"])

    try do
      handle_callback(data, ctx, allowed)
    rescue
      error ->
        Logger.error("[worker] Telegram action failed: #{Exception.message(error)}")
        answer(ctx, callback, t(de, "Aktion fehlgeschlagen – Details im Chat", "Action failed – details in chat"))

        _ =
          API.send_message(
            tenant_id,
            bot,
            chat_id,
            "<b>#{t(de, "Aktion fehlgeschlagen", "Action failed")}</b>\n#{friendly_lines(error, error_context(data))}"
          )

        :ok
    end
  end

  def process(tenant_id, bot, %{"message" => message}) when is_map(message) do
    text = message["text"]

    cond do
      not is_binary(text) or text == "" or get_in(message, ["from", "is_bot"]) == true -> :ok
      command = command(message) -> HandlerMenus.command(tenant_id, bot, message, command)
      true -> reply(tenant_id, bot, message)
    end
  end

  def process(_tenant_id, _bot, _update), do: :ok

  defp to_int(value) when is_integer(value), do: value

  defp to_int(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, _} -> n
      _ -> 0
    end
  end

  defp to_int(_), do: 0

  @doc "Command without @bot suffix (lower-case), or nil."
  def command(message) do
    first =
      (message["text"] || "")
      |> to_string()
      |> String.trim()
      |> String.split(~r/\s+/, parts: 2)
      |> List.first()
      |> to_string()

    first = String.downcase(first)
    if String.starts_with?(first, "/"), do: first |> String.split("@") |> List.first()
  end

  defp error_context(data) do
    cond do
      Enum.any?(~w(draft: regen: shorter: friendly: translate:), &String.starts_with?(data, &1)) -> :openai
      String.starts_with?(data, "publish:") -> :appstore
      true -> :generic
    end
  end

  # ------------------------------------------------------------------------------------------- callbacks

  defp handle_callback("menu:help", ctx, _allowed) do
    HandlerMenus.send_help(ctx, ctx.chat_id, ctx.de)
    answer(ctx, ctx.callback)
  end

  defp handle_callback("menu:status", ctx, _allowed) do
    HandlerMenus.send_status(ctx, ctx.chat_id, to_string(ctx.from["id"] || "—"), ctx.from, ctx.de)
    answer(ctx, ctx.callback)
  end

  defp handle_callback(_data, ctx, false),
    do: answer(ctx, ctx.callback, t(ctx.de, "Nicht berechtigt", "Not authorized"))

  defp handle_callback("menu:pending", ctx, _), do: menu(ctx, &HandlerMenus.send_pending/1)
  defp handle_callback("menu:apps", ctx, _), do: menu(ctx, &HandlerMenus.send_apps/1)
  defp handle_callback("next:review", ctx, _), do: menu(ctx, &HandlerMenus.send_next_review(&1, nil))
  defp handle_callback("next:draft", ctx, _), do: menu(ctx, &HandlerMenus.send_next_draft/1)
  defp handle_callback("pending:apple", ctx, _), do: menu(ctx, &HandlerMenus.send_apple_pending/1)
  defp handle_callback("pending:snoozed", ctx, _), do: menu(ctx, &HandlerMenus.send_snoozed/1)

  defp handle_callback("poll:now", ctx, _) do
    answer(ctx, ctx.callback, t(ctx.de, "Prüfung gestartet", "Check started"))
    _ = ReviewRelay.Notifications.Ext.call(ReviewRelay.Reviews.Poller, :poll_tenant, [ctx.tenant_id, []])
    HandlerMenus.send_pending(ctx)
  end

  defp handle_callback("appnext:" <> app_id, ctx, _), do: menu(ctx, &HandlerMenus.send_next_review(&1, app_id))
  defp handle_callback("app:" <> app_id, ctx, _), do: menu(ctx, &HandlerMenus.send_app_detail(&1, app_id))

  defp handle_callback("draft:" <> review_id, ctx, _) do
    HandlerDrafts.create_draft_and_send(ctx, review_id, nil, nil)
    answer(ctx, ctx.callback, t(ctx.de, "Entwurf erstellt", "Draft created"))
  end

  defp handle_callback("manual:" <> review_id, ctx, _) do
    HandlerDrafts.create_manual_input_request(ctx, review_id, nil)
    answer(ctx, ctx.callback, t(ctx.de, "Antworttext eingeben", "Enter response text"))
  end

  defp handle_callback("more:" <> review_id, ctx, _) do
    {review, app} = review_and_app!(ctx, review_id)
    store = ReviewMessages.store_url_for_app(app, review.source)

    edit!(
      ctx,
      ctx.chat_id,
      ctx.message_id,
      ReviewMessages.review_message(app.name, review, ctx.de),
      ReviewMessages.more_keyboard(review.id, store, ctx.de)
    )

    answer(ctx, ctx.callback)
  end

  defp handle_callback("backreview:" <> review_id, ctx, _) do
    {review, app} = review_and_app!(ctx, review_id)

    edit!(
      ctx,
      ctx.chat_id,
      ctx.message_id,
      ReviewMessages.review_message(app.name, review, ctx.de),
      ReviewMessages.review_keyboard(review.id, ctx.de)
    )

    answer(ctx, ctx.callback)
  end

  defp handle_callback("snooze:" <> review_id, ctx, _) do
    {review, app} = review_and_app!(ctx, review_id)

    edit!(
      ctx,
      ctx.chat_id,
      ctx.message_id,
      ReviewMessages.review_message(app.name, review, ctx.de),
      ReviewMessages.snooze_keyboard(review.id, ctx.de)
    )

    answer(ctx, ctx.callback)
  end

  defp handle_callback("sn1h:" <> id, ctx, _), do: snooze(ctx, id, 3600)
  defp handle_callback("sn4h:" <> id, ctx, _), do: snooze(ctx, id, 4 * 3600)
  defp handle_callback("sn1d:" <> id, ctx, _), do: snooze(ctx, id, 24 * 3600)
  defp handle_callback("sn3d:" <> id, ctx, _), do: snooze(ctx, id, 3 * 24 * 3600)

  defp handle_callback("translate:" <> review_id, ctx, _) do
    {review, _app} = review_and_app!(ctx, review_id)

    translation =
      ReviewRelay.Notifications.Ext.call(ReviewRelay.AI.Drafts, :translate_review, [
        ctx.tenant_id,
        review,
        if(ctx.de, do: "de", else: "en")
      ])
      |> ok!(:openai)

    text = [translation[:title], translation[:body]] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join("\n\n")

    send!(ctx, ctx.chat_id, "<b>#{t(ctx.de, "Übersetzung", "Translation")}</b>\n\n#{API.escape(text)}", %{
      inline_keyboard: [
        [
          %{text: t(ctx.de, "✨ AI-Vorschlag", "✨ AI draft"), callback_data: "draft:#{review_id}"},
          %{text: t(ctx.de, "✍️ Antworten", "✍️ Reply"), callback_data: "manual:#{review_id}"}
        ]
      ]
    })

    answer(ctx, ctx.callback, t(ctx.de, "Übersetzt", "Translated"))
  end

  defp handle_callback("details:" <> review_id, ctx, _), do: menu(ctx, &HandlerMenus.show_review_details(&1, review_id))

  defp handle_callback("ignore:" <> review_id, ctx, _) do
    {review, app} = review_and_app!(ctx, review_id)
    Data.update!(ctx.tenant_id, review, %{status: "ignored", snoozed_until: nil})

    edit!(
      ctx,
      ctx.chat_id,
      ctx.message_id,
      "#{ReviewMessages.review_message(app.name, review, ctx.de)}\n\n<b>#{t(ctx.de, "Ignoriert.", "Ignored.")}</b>"
    )

    answer(ctx, ctx.callback, t(ctx.de, "Ignoriert", "Ignored"))
  end

  defp handle_callback("discard:" <> draft_id, ctx, _), do: HandlerDrafts.discard(ctx, draft_id)
  defp handle_callback("regen:" <> draft_id, ctx, _), do: HandlerDrafts.revise(ctx, draft_id, :regen)
  defp handle_callback("shorter:" <> draft_id, ctx, _), do: HandlerDrafts.revise(ctx, draft_id, :shorter)
  defp handle_callback("friendly:" <> draft_id, ctx, _), do: HandlerDrafts.revise(ctx, draft_id, :friendly)
  defp handle_callback("edit:" <> draft_id, ctx, _), do: HandlerDrafts.edit(ctx, draft_id)
  defp handle_callback("publish:" <> draft_id, ctx, _), do: HandlerDrafts.publish(ctx, draft_id)

  defp handle_callback(_unknown, ctx, _),
    do: answer(ctx, ctx.callback, t(ctx.de, "Unbekannte Aktion", "Unknown action"))

  defp menu(ctx, fun) do
    fun.(ctx)
    answer(ctx, ctx.callback)
  end

  @doc "Review and app of a callback or raises (\"Review not found\")."
  def review_and_app!(ctx, review_id) do
    review = Data.review(ctx.tenant_id, review_id)
    app = review && Data.app(ctx.tenant_id, review.app_id)
    if is_nil(review) or is_nil(app), do: raise(ActionError, error: "Review not found", context: :generic)
    {review, app}
  end

  defp snooze(ctx, review_id, seconds) do
    {review, app} = review_and_app!(ctx, review_id)
    until = DateTime.add(DateTime.utc_now(), seconds, :second)
    Data.update!(ctx.tenant_id, review, %{status: "snoozed", snoozed_until: until})
    when_text = ReviewMessages.local_datetime(until, ctx.de)

    edit!(
      ctx,
      ctx.chat_id,
      ctx.message_id,
      "#{ReviewMessages.review_message(app.name, review, ctx.de)}\n\n<b>#{t(ctx.de, "Zurückgestellt bis", "Snoozed until")}: #{API.escape(when_text)}</b>"
    )

    answer(ctx, ctx.callback, t(ctx.de, "Zurückgestellt", "Snoozed"))

    ReviewRelay.Audit.log(ctx.tenant_id, "review.snoozed",
      entity_type: "review",
      entity_id: review_id,
      actor: "telegram:#{ctx.from["id"] || "unknown"}",
      detail: %{until: DateTime.to_iso8601(until)}
    )
  end

  # ------------------------------------------------------------------------------------------- replies

  defp reply(tenant_id, bot, message) do
    chat_id = message |> get_in(["chat", "id"]) |> to_string()
    from = message["from"] || %{}
    replied = message |> get_in(["reply_to_message", "message_id"])
    instruction = message["text"] |> to_string() |> String.trim()

    if is_nil(replied) or instruction == "" or not actor_allowed?(tenant_id, bot.id, chat_id, from["id"]) do
      :ok
    else
      de = ReviewMessages.german?(from)
      ctx = %{tenant_id: tenant_id, bot: bot, chat_id: chat_id, from: from, de: de, telegram_user_id: from["id"]}

      try do
        HandlerDrafts.reply(ctx, to_string(replied), instruction)
      rescue
        error ->
          Logger.error("[worker] Telegram draft reply failed: #{Exception.message(error)}")

          _ =
            API.send_message(
              tenant_id,
              bot,
              chat_id,
              "<b>#{t(de, "Entwurf konnte nicht erstellt werden", "Draft could not be created")}</b>\n#{friendly_lines(error, :openai)}"
            )

          :ok
      end
    end
  end
end
