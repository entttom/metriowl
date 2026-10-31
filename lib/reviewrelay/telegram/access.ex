defmodule ReviewRelay.Telegram.Access do
  @moduledoc """
  Authorization of an incoming Telegram update before any handling (port of src/lib/telegram-access.ts).

  Target/chat rules come first (the chat must be an enabled target of this bot, the Telegram user must be in the
  target's allowed user ids when that list is set), then the role checks of `ReviewRelay.Telegram.Authorization`
  (which may auto-claim a review for an editor). Returns `%{allowed: boolean, reason: String.t() | nil}`.
  """

  require Ash.Query
  alias ReviewRelay.Notifications.Data
  alias ReviewRelay.Reviews.{ReviewDelivery, ReviewDraft}
  alias ReviewRelay.Telegram.{Authorization, ReviewMessages}

  @admin_callbacks ~w(debug:ping debug:ai poll:now)
  @overview_callbacks ~w(menu:pending menu:apps next:review next:draft pending:apple pending:snoozed)
  @target_prefixes ~w(app: appnext: more: backreview: details: draft: manual: snooze: sn1h: sn4h: sn1d: sn3d: translate: ignore: discard: regen: shorter: friendly: edit: publish:)
  @read_prefixes ~w(more: backreview: details:)
  @work_prefixes ~w(draft: manual: snooze: sn1h: sn4h: sn1d: sn3d: translate: ignore:)
  @draft_prefixes ~w(discard: regen: shorter: friendly: edit: publish:)

  defp allowed, do: %{allowed: true, reason: nil}
  defp denied(reason), do: %{allowed: false, reason: reason}

  defp decision(%{allowed: true}), do: allowed()
  defp decision(%{reason: reason}), do: denied(reason || "Diese Aktion ist nicht erlaubt.")

  @doc "Telegram user id of the update (callback or message sender)."
  def user_id(update) do
    get_in(update, ["callback_query", "from", "id"]) || get_in(update, ["message", "from", "id"])
  end

  @doc "Chat id of the update as string (\"\" when unknown)."
  def chat_id(update) do
    (get_in(update, ["callback_query", "message", "chat", "id"]) || get_in(update, ["message", "chat", "id"]) || "")
    |> to_string()
  end

  @doc "Target/chat/allowed-user check of an update."
  def target_actor_allowed(tenant_id, bot_id, update) do
    chat = chat_id(update)
    user = user_id(update)

    if chat == "" or is_nil(user) do
      denied("Telegram-Chat oder Benutzer konnte nicht eindeutig bestimmt werden.")
    else
      case ReviewMessages.target_for_chat(tenant_id, bot_id, chat) do
        %{enabled: true} = target ->
          ids = allowed_ids(target.allowed_user_ids)

          if ids != [] and to_string(user) not in ids,
            do: denied("Deine Telegram User-ID ist für dieses Telegram-Ziel nicht freigegeben."),
            else: allowed()

        _ ->
          denied("Dieser Telegram-Chat ist in ReviewRelay nicht als aktives Ziel freigegeben.")
      end
    end
  end

  @doc "Comma-separated allowed ids as a list."
  def allowed_ids(value),
    do: value |> to_string() |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

  @doc "Decides whether the update may be handled."
  def authorize_update(tenant_id, bot_id, update) do
    case update do
      %{"callback_query" => callback} when is_map(callback) -> authorize_callback(tenant_id, bot_id, update, callback)
      _ -> authorize_message(tenant_id, bot_id, update, update["message"])
    end
  end

  defp authorize_callback(tenant_id, bot_id, update, callback) do
    data = to_string(callback["data"] || "")
    telegram_user = user_id(update)
    target_check = if requires_target?(data), do: target_actor_allowed(tenant_id, bot_id, update), else: allowed()

    cond do
      not target_check.allowed ->
        target_check

      data in @admin_callbacks ->
        decision(Authorization.ensure_admin(tenant_id, telegram_user))

      data in @overview_callbacks ->
        overview_read(tenant_id, telegram_user)

      String.starts_with?(data, "appnext:") ->
        app_read(tenant_id, telegram_user, String.replace_prefix(data, "appnext:", ""))

      String.starts_with?(data, "app:") ->
        app_read(tenant_id, telegram_user, String.replace_prefix(data, "app:", ""))

      id = suffix(data, @read_prefixes) ->
        decision(Authorization.ensure_review_read(tenant_id, telegram_user, id))

      id = suffix(data, @work_prefixes) ->
        decision(Authorization.ensure_review_work(tenant_id, telegram_user, id))

      draft_id = suffix(data, @draft_prefixes) ->
        case Data.draft(tenant_id, draft_id) do
          nil -> denied("Der zugehörige Antwortentwurf wurde nicht gefunden.")
          draft -> decision(Authorization.ensure_review_work(tenant_id, telegram_user, draft.review_id))
        end

      true ->
        allowed()
    end
  end

  defp authorize_message(tenant_id, bot_id, update, message) do
    if not is_map(message) or get_in(message, ["from", "is_bot"]) == true do
      allowed()
    else
      command =
        (message["text"] || "")
        |> to_string()
        |> String.trim()
        |> String.split(~r/\s+/, parts: 2)
        |> List.first()
        |> to_string()
        |> String.downcase()
        |> String.split("@")
        |> List.first()

      cond do
        command in ["/pending", "/apps"] ->
          with %{allowed: true} <- target_actor_allowed(tenant_id, bot_id, update),
               do: overview_read(tenant_id, user_id(update))

        not is_map(message["reply_to_message"]) ->
          allowed()

        true ->
          case review_id_for_reply(tenant_id, message) do
            nil ->
              allowed()

            review_id ->
              with %{allowed: true} <- target_actor_allowed(tenant_id, bot_id, update),
                   do: decision(Authorization.ensure_review_work(tenant_id, user_id(update), review_id))
          end
      end
    end
  end

  defp requires_target?(data),
    do:
      data in @admin_callbacks or data in @overview_callbacks or
        Enum.any?(@target_prefixes, &String.starts_with?(data, &1))

  defp suffix(data, prefixes) do
    Enum.find_value(prefixes, fn prefix ->
      if String.starts_with?(data, prefix), do: String.replace_prefix(data, prefix, "")
    end)
  end

  defp app_read(tenant_id, telegram_user, app_id) do
    case Authorization.ensure_identity(tenant_id, telegram_user) do
      %{allowed: false} = result ->
        decision(result)

      %{user: nil} ->
        allowed()

      %{user: %{enabled: false}} ->
        denied("Dein ReviewRelay-Benutzer ist deaktiviert.")

      %{user: user} ->
        if Data.app(tenant_id, app_id) && ReviewRelay.Auth.Access.user_can_access_app?(tenant_id, user, app_id),
          do: allowed(),
          else: denied("Du hast in ReviewRelay keinen Zugriff auf diese App.")
    end
  end

  defp overview_read(tenant_id, telegram_user) do
    case Authorization.ensure_identity(tenant_id, telegram_user) do
      %{allowed: false} = result ->
        decision(result)

      %{user: nil} ->
        allowed()

      %{user: %{enabled: false}} ->
        denied("Dein ReviewRelay-Benutzer ist deaktiviert.")

      %{user: user} ->
        if user.role == "admin" or user.access_all_apps,
          do: allowed(),
          else:
            denied(
              "Die Telegram-Sammelansicht ist bei eingeschränkten App-Rechten nicht verfügbar. Nutze die Web-Inbox oder eine konkrete Review-Nachricht."
            )
    end
  end

  @doc "Review id for a reply to a bot message (review delivery or draft message), else nil."
  def review_id_for_reply(tenant_id, message) do
    chat = message |> get_in(["chat", "id"]) |> to_string()
    replied = message |> get_in(["reply_to_message", "message_id"]) |> to_string()

    if chat == "" or replied == "" do
      nil
    else
      delivery =
        ReviewDelivery
        |> Ash.Query.filter(telegram_chat_id == ^chat and telegram_message_id == ^replied)
        |> Ash.Query.limit(1)
        |> Ash.read_one!(Data.opts(tenant_id))

      if delivery do
        delivery.review_id
      else
        case ReviewDraft
             |> Ash.Query.filter(telegram_chat_id == ^chat and telegram_message_id == ^replied)
             |> Ash.Query.limit(1)
             |> Ash.read_one!(Data.opts(tenant_id)) do
          nil -> nil
          draft -> draft.review_id
        end
      end
    end
  end
end
