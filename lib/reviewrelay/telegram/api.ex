defmodule ReviewRelay.Telegram.API do
  @moduledoc """
  Telegram Bot API client (port of src/lib/telegram.ts) over `ReviewRelay.ExternalHTTP.vendor_request/3`.

  Every call is bounded: `getUpdates` waits `(timeout + 15)` s, all other methods 20 s; answers are capped at 4 MB
  (getUpdates returns at most 100 updates). Errors are `{:error, %ReviewRelay.UserError{}}` with Telegram's sanitized
  `description` (control characters removed, ≤ 300 characters) – never the token or the raw body.
  """

  alias ReviewRelay.UserError

  @base "https://api.telegram.org"
  @max_body 4 * 1024 * 1024

  @doc "Calls a Bot API method with the bot's (encrypted) token. Returns `{:ok, result}`."
  def call(tenant_id, bot, method, payload) do
    case ReviewRelay.Crypto.decrypt_secret(tenant_id, bot.token_encrypted) do
      {:ok, token} ->
        request(token, method, payload)

      _ ->
        {:error,
         UserError.new("Telegram-Bot-Token kann nicht entschlüsselt werden.", "Telegram bot token cannot be decrypted.")}
    end
  end

  @doc "Calls a Bot API method with a plain token."
  def request(token, method, payload) do
    timeout =
      if method == "getUpdates",
        do: ((payload[:timeout] || payload["timeout"] || 0) + 15) * 1000,
        else: 20_000

    case ReviewRelay.ExternalHTTP.vendor_request(:post, "#{@base}/bot#{token}/#{method}",
           json: payload,
           timeout: timeout,
           max_body: @max_body,
           label: "Telegram"
         ) do
      {:ok, %{status: status, body: body}} ->
        case Jason.decode(body) do
          {:ok, %{"ok" => true} = json} when status in 200..299 -> {:ok, json["result"]}
          {:ok, json} when is_map(json) -> {:error, api_error(json, status)}
          _ -> {:error, api_error(%{}, status)}
        end

      {:error, error} ->
        {:error, error}
    end
  end

  defp api_error(json, status) do
    text =
      case json["description"] do
        description when is_binary(description) and description != "" ->
          description |> String.replace(~r/[\x{0000}-\x{001f}\x{007f}]+/u, " ") |> String.slice(0, 300)

        _ ->
          "Telegram API #{status}"
      end

    UserError.new(text, text)
  end

  @doc ~S|Identity of a token (`getMe`): `{:ok, %{"id" => …, "username" => …}}`.|
  def get_me(token) do
    case request(token, "getMe", %{}) do
      {:ok, %{} = result} -> {:ok, result}
      {:ok, _} -> {:error, UserError.new("Telegram bot token is invalid", "Telegram bot token is invalid")}
      error -> error
    end
  end

  def delete_webhook(tenant_id, bot), do: call(tenant_id, bot, "deleteWebhook", %{drop_pending_updates: false})

  @commands_en [
    %{command: "menu", description: "Open the ReviewRelay menu"},
    %{command: "pending", description: "Show pending review work"},
    %{command: "apps", description: "Show configured apps"},
    %{command: "status", description: "Show bot, chat and user status"},
    %{command: "chatid", description: "Show this chat ID"},
    %{command: "help", description: "How ReviewRelay works"}
  ]

  @commands_de [
    %{command: "menu", description: "ReviewRelay-Menü öffnen"},
    %{command: "pending", description: "Offene Review-Vorgänge anzeigen"},
    %{command: "apps", description: "Konfigurierte Apps anzeigen"},
    %{command: "status", description: "Bot-, Chat- und Benutzerstatus anzeigen"},
    %{command: "chatid", description: "Chat-ID dieses Chats anzeigen"},
    %{command: "help", description: "So funktioniert ReviewRelay"}
  ]

  @doc "Command list (default, de, en) and the commands menu button."
  def configure_commands(tenant_id, bot) do
    with {:ok, _} <- call(tenant_id, bot, "setMyCommands", %{commands: @commands_en}),
         {:ok, _} <- call(tenant_id, bot, "setMyCommands", %{commands: @commands_de, language_code: "de"}),
         {:ok, _} <- call(tenant_id, bot, "setMyCommands", %{commands: @commands_en, language_code: "en"}),
         {:ok, _} <- call(tenant_id, bot, "setChatMenuButton", %{menu_button: %{type: "commands"}}),
         do: :ok
  end

  @doc "Long poll (`timeout` seconds)."
  def get_updates(tenant_id, bot, offset, timeout \\ 30) do
    case call(tenant_id, bot, "getUpdates", %{
           offset: offset,
           timeout: timeout,
           allowed_updates: ["message", "callback_query"]
         }) do
      {:ok, updates} when is_list(updates) -> {:ok, updates}
      {:ok, _} -> {:ok, []}
      error -> error
    end
  end

  @doc ~S|sendMessage (HTML, no link previews). Returns `{:ok, %{"message_id" => …, "chat" => …}}`.|
  def send_message(tenant_id, bot, chat_id, text, reply_markup \\ nil) do
    call(tenant_id, bot, "sendMessage", message_payload(%{chat_id: chat_id, text: text}, reply_markup))
  end

  def edit_message(tenant_id, bot, chat_id, message_id, text, reply_markup \\ nil) do
    call(
      tenant_id,
      bot,
      "editMessageText",
      message_payload(%{chat_id: chat_id, message_id: message_id, text: text}, reply_markup)
    )
  end

  def answer_callback(tenant_id, bot, callback_query_id, text \\ nil) do
    payload = %{callback_query_id: callback_query_id}
    call(tenant_id, bot, "answerCallbackQuery", if(text, do: Map.put(payload, :text, text), else: payload))
  end

  defp message_payload(payload, reply_markup) do
    payload = Map.merge(payload, %{parse_mode: "HTML", disable_web_page_preview: true})
    if reply_markup, do: Map.put(payload, :reply_markup, reply_markup), else: payload
  end

  @doc "Escapes `&`, `<`, `>` for Telegram HTML."
  def escape(nil), do: ""

  def escape(value) do
    value |> to_string() |> String.replace("&", "&amp;") |> String.replace("<", "&lt;") |> String.replace(">", "&gt;")
  end
end
