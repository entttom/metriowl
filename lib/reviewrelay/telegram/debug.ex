defmodule ReviewRelay.Telegram.Debug do
  @moduledoc """
  Telegram test of the debug page: `send_test/2` sends the demo message (`/api/debug/telegram`), and the debug
  callbacks (`processDebugTelegramCallback` of src/worker.ts) answer its buttons: `debug:ping` proves the
  long-polling return path, `debug:ai` runs the OpenAI connection test.
  """

  require Logger
  alias ReviewRelay.Notifications.{Ext, Feedback}
  alias ReviewRelay.Telegram.API

  @demo_input Enum.join(
                [
                  "App: ReviewRelay Demo",
                  "Rating: 2/5",
                  "Territory: AT",
                  "Review title: Benachrichtigungen kommen zu spät",
                  "Review body: Die App ist grundsätzlich gut, aber neue Bewertungen werden manchmal erst verspätet angezeigt.",
                  "Human instruction: Thank the reviewer and acknowledge the problem. Do not claim that a fix already exists and do not promise a release date."
                ],
                "\n\n"
              )

  @doc """
  Sends the debug test message with the two test buttons to an enabled target (`/api/debug/telegram`).
  Returns `:ok` or `{:error, %ReviewRelay.UserError{}}`; the caller writes the audit event.
  """
  def send_test(tenant_id, target_id) do
    target = ReviewRelay.Telegram.ReviewMessages.enabled_target(tenant_id, target_id)
    bot = target && ReviewRelay.Telegram.ReviewMessages.bot_for_target(tenant_id, target)

    cond do
      is_nil(target) ->
        {:error,
         ReviewRelay.UserError.new(
           "Das ausgewählte Telegram-Ziel wurde nicht gefunden oder ist deaktiviert.",
           "The selected Telegram target was not found or is disabled."
         )}

      is_nil(bot) ->
        {:error, ReviewRelay.UserError.new("Telegram-Bot nicht gefunden.", "Telegram bot not found.")}

      true ->
        text =
          Enum.join(
            [
              "<b>ReviewRelay Debug-Test</b>",
              "",
              "★★★★☆",
              "<b>Testbewertung</b>",
              "Das ist eine sichere Demo-Bewertung. Sie wurde nicht aus App Store Connect geladen und kann nicht veröffentlicht werden.",
              "",
              "Teste entweder nur den Telegram-Rückweg oder den kompletten Weg Telegram → ReviewRelay → OpenAI → Telegram."
            ],
            "\n"
          )

        keyboard = %{
          inline_keyboard: [
            [%{text: "✅ Rückweg testen", callback_data: "debug:ping"}],
            [%{text: "✨ AI-Demo testen", callback_data: "debug:ai"}]
          ]
        }

        case API.send_message(tenant_id, bot, target.chat_id, text, keyboard) do
          {:ok, _} -> :ok
          {:error, _} = error -> error
        end
    end
  end

  @doc "Handles debug callbacks; returns true when the update was one."
  def handle(tenant_id, bot, %{"callback_query" => %{"data" => data} = callback})
      when data in ["debug:ping", "debug:ai"] do
    chat_id = callback |> get_in(["message", "chat", "id"]) |> to_string()
    message_id = get_in(callback, ["message", "message_id"])
    user_id = get_in(callback, ["from", "id"])

    if data == "debug:ping" do
      _ = API.answer_callback(tenant_id, bot, callback["id"], "ReviewRelay Long Polling funktioniert.")

      if chat_id != "" and message_id do
        original = get_in(callback, ["message", "text"]) || "ReviewRelay Debug-Test"

        _ =
          API.edit_message(
            tenant_id,
            bot,
            chat_id,
            message_id,
            "#{API.escape(original)}\n\n<b>✅ Rückweg erfolgreich</b>\nTelegram → ReviewRelay wurde per Long Polling empfangen."
          )
      end

      ReviewRelay.Audit.log(
        tenant_id,
        "debug.telegram_callback_received",
        [entity_type: "telegram_bot", entity_id: bot.id, detail: %{chatId: chat_id, userId: user_id}] ++
          ReviewRelay.Telegram.Authorization.audit_identity(tenant_id, user_id)
      )
    else
      ai_test(tenant_id, bot, callback, chat_id, user_id)
    end

    true
  end

  def handle(_tenant_id, _bot, _update), do: false

  defp ai_test(tenant_id, bot, callback, chat_id, user_id) do
    _ = API.answer_callback(tenant_id, bot, callback["id"], "AI-Demo läuft …")

    params = %{
      instructions: "You write short, friendly and factual App Store review responses.",
      input: @demo_input,
      max_output_tokens: 500
    }

    case Ext.call(ReviewRelay.AI.OpenAI, :respond, [tenant_id, "connection_test", params, []]) do
      {:ok, %{text: text, model: model}} when is_binary(text) and text != "" ->
        if chat_id != "" do
          _ =
            API.send_message(
              tenant_id,
              bot,
              chat_id,
              "<b>✅ AI-Demo erfolgreich</b>\n\nModell: <code>#{API.escape(model)}</code>\n\n<b>Demo-Antwort</b>\n#{API.escape(text)}"
            )
        end

        ReviewRelay.Audit.log(
          tenant_id,
          "debug.telegram_openai_test_completed",
          [
            entity_type: "telegram_bot",
            entity_id: bot.id,
            detail: %{chatId: chat_id, model: model, userId: user_id}
          ] ++ ReviewRelay.Telegram.Authorization.audit_identity(tenant_id, user_id)
        )

      other ->
        error = if match?({:error, _}, other), do: elem(other, 1), else: "OpenAI returned an empty response"
        %{message: message, detail: detail} = Feedback.friendly(error, :openai)
        detail_text = if detail, do: "\n" <> API.escape(detail.de), else: ""
        Logger.error("[worker] Telegram → OpenAI debug flow failed for bot #{bot.id}")

        if chat_id != "" do
          _ =
            API.send_message(
              tenant_id,
              bot,
              chat_id,
              "<b>❌ AI-Demo fehlgeschlagen</b>\n#{API.escape(message.de)}#{detail_text}"
            )
        end
    end
  end
end
