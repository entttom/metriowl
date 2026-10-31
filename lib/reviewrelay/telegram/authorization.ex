defmodule ReviewRelay.Telegram.Authorization do
  @moduledoc """
  Who may do what through Telegram (Telegram part of src/lib/review-collaboration.ts).

  A Telegram user id is mapped to a ReviewRelay user (`users.telegram_user_id`). As long as the tenant has no users at
  all, unlinked Telegram users are allowed (first setup); afterwards every action needs a linked, enabled user with
  access to the app. Working on a review (drafts, replies, snooze, publish) needs the editor or admin role; an
  editor working on an unassigned review claims it atomically.

  Every function returns `%{allowed: boolean, reason: String.t() | nil, user: user | nil}`.
  """

  import Ecto.Query, only: [from: 2]
  alias ReviewRelay.Notifications.{Core, Data}

  defp allow(user), do: %{allowed: true, reason: nil, user: user}
  defp deny(reason, user), do: %{allowed: false, reason: reason, user: user}

  @doc "Linked user of a Telegram user id, or nil."
  def linked_user(tenant_id, telegram_user_id), do: Data.user_by_telegram_id(tenant_id, telegram_user_id)

  @doc """
  Audit identity of a Telegram update (TS `audit()` inside `runWithAuditContext({telegramUserId})`): actor
  `telegram:<id>` and the linked user's id; plain `telegram` without a sender id.
  """
  def audit_identity(tenant_id, telegram_user_id) when telegram_user_id not in [nil, ""] do
    user = linked_user(tenant_id, telegram_user_id)
    [actor: "telegram:#{telegram_user_id}", user_id: user && user.id]
  end

  def audit_identity(_tenant_id, _telegram_user_id), do: [actor: "telegram", user_id: nil]

  def ensure_identity(tenant_id, telegram_user_id) do
    case linked_user(tenant_id, telegram_user_id) do
      nil ->
        if Data.any_user?(tenant_id),
          do:
            deny(
              "Deine Telegram User-ID ist keinem ReviewRelay-Benutzer zugeordnet. Bitte einen Admin, sie unter Benutzer zu verknüpfen.",
              nil
            ),
          else: allow(nil)

      user ->
        allow(user)
    end
  end

  def ensure_review_read(tenant_id, telegram_user_id, review_id) do
    with %{allowed: true, user: user} when not is_nil(user) <- ensure_identity(tenant_id, telegram_user_id) do
      review = Data.review(tenant_id, review_id)

      cond do
        not user.enabled ->
          deny("Dein ReviewRelay-Benutzer ist deaktiviert.", user)

        is_nil(review) ->
          deny("Der Review wurde nicht gefunden.", user)

        is_nil(Data.app(tenant_id, review.app_id)) or
            not ReviewRelay.Auth.Access.user_can_access_app?(tenant_id, user, review.app_id) ->
          deny("Du hast in ReviewRelay keinen Zugriff auf diese App.", user)

        true ->
          allow(user)
      end
    end
  end

  def ensure_review_work(tenant_id, telegram_user_id, review_id) do
    with %{allowed: true, user: user} when not is_nil(user) <-
           ensure_review_read(tenant_id, telegram_user_id, review_id) do
      case user.role do
        "viewer" -> deny("Deine Rolle „Leser“ darf Reviews nicht bearbeiten oder veröffentlichen.", user)
        "admin" -> allow(user)
        _ -> editor_work(tenant_id, telegram_user_id, review_id, user)
      end
    end
  end

  defp editor_work(tenant_id, telegram_user_id, review_id, user) do
    review = Data.review(tenant_id, review_id)

    cond do
      is_nil(review) ->
        deny("Der Review wurde nicht gefunden.", user)

      review.status == "awaiting_approval" ->
        deny(
          "Dieser Review wartet bereits auf Admin-Freigabe und ist bis zur Entscheidung für Bearbeiter gesperrt.",
          user
        )

      review.assigned_user_id && review.assigned_user_id != user.id ->
        deny("Dieser Review ist bereits einem anderen Bearbeiter zugewiesen.", user)

      is_nil(review.assigned_user_id) ->
        claim(tenant_id, telegram_user_id, review, user)

      true ->
        allow(user)
    end
  end

  # Claim atomically: two editors clicking at the same time must not both get the review.
  defp claim(tenant_id, telegram_user_id, review, user) do
    now = NaiveDateTime.utc_now()

    {count, _} =
      ReviewRelay.Repo.update_all(
        from(r in "reviews",
          where: r.id == ^review.id and is_nil(r.assigned_user_id),
          update: [
            set: [assigned_user_id: ^user.id, assigned_at: ^now, updated_at: ^now],
            inc: [edit_version: 1]
          ]
        ),
        [],
        prefix: ReviewRelay.Tenancy.prefix(tenant_id)
      )

    if count == 1 do
      ReviewRelay.Audit.log(tenant_id, "review.assigned",
        entity_type: "review",
        entity_id: review.id,
        user_id: user.id,
        actor: "telegram:#{telegram_user_id}",
        detail: %{assignedUserId: user.id, automatic: true}
      )

      Core.notify_assignment(tenant_id, review, user.id, nil)
      allow(user)
    else
      case Data.review(tenant_id, review.id) do
        %{assigned_user_id: id} when id == user.id -> allow(user)
        _ -> deny("Dieser Review wurde gerade von einem anderen Bearbeiter übernommen.", user)
      end
    end
  end

  def ensure_admin(tenant_id, telegram_user_id) do
    with %{allowed: true, user: user} when not is_nil(user) <- ensure_identity(tenant_id, telegram_user_id) do
      cond do
        not user.enabled -> deny("Dein ReviewRelay-Benutzer ist deaktiviert.", user)
        user.role != "admin" -> deny("Diese Telegram-Aktion ist nur für ReviewRelay-Admins verfügbar.", user)
        true -> allow(user)
      end
    end
  end
end
