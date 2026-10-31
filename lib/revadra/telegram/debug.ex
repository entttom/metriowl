defmodule Revadra.Telegram.Debug do
  @moduledoc """
  Debug callbacks of the server debug page's Telegram test message (`processDebugTelegramCallback` of src/worker.ts):
  `debug:ping` proves the long-polling return path, `debug:ai` runs the OpenAI connection test.
  """

  require Logger
  alias Revadra.Notifications.{Ext, Feedback}
  alias Revadra.Telegram.API

  @demo_input Enum.join(
                [
                  "App: Revadra Demo",
                  "Rating: 2/5",
                  "Territory: AT",
                  "Review title: Benachrichtigungen kommen zu spät",
                  "Review body: Die App ist grundsätzlich gut, aber neue Bewertungen werden manchmal erst verspätet angezeigt.",
                  "Human instruction: Thank the reviewer and acknowledge the problem. Do not claim that a fix already exists and do not promise a release date."
                ],
                "\n\n"
              )

  @doc "Handles debug callbacks; returns true when the update was one."
  def handle(tenant_id, bot, %{"callback_query" => %{"data" => data} = callback})
      when data in ["debug:ping", "debug:ai"] do
    chat_id = callback |> get_in(["message", "chat", "id"]) |> to_string()
    message_id = get_in(callback, ["message", "message_id"])
    user_id = get_in(callback, ["from", "id"])

    if data == "debug:ping" do
      _ = API.answer_callback(tenant_id, bot, callback["id"], "Revadra Long Polling funktioniert.")

      if chat_id != "" and message_id do
        original = get_in(callback, ["message", "text"]) || "Revadra Debug-Test"

        _ =
          API.edit_message(
            tenant_id,
            bot,
            chat_id,
            message_id,
            "#{API.escape(original)}\n\n<b>✅ Rückweg erfolgreich</b>\nTelegram → Revadra wurde per Long Polling empfangen."
          )
      end

      Revadra.Audit.log(tenant_id, "debug.telegram_callback_received",
        entity_type: "telegram_bot",
        entity_id: bot.id,
        actor: "telegram",
        detail: %{chatId: chat_id, userId: user_id}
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

    case Ext.call(Revadra.AI.OpenAI, :respond, [tenant_id, "connection_test", params, []]) do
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

        Revadra.Audit.log(tenant_id, "debug.telegram_openai_test_completed",
          entity_type: "telegram_bot",
          entity_id: bot.id,
          actor: "telegram",
          detail: %{chatId: chat_id, model: model, userId: user_id}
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
