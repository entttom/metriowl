defmodule ReviewRelay.Reviews.Collaboration do
  @moduledoc """
  Work permissions and draft staleness (owner: Reviews, port of `src/lib/review-collaboration.ts`).
  """

  require Ash.Query

  alias ReviewRelay.Accounts.User
  alias ReviewRelay.Auth.Access
  alias ReviewRelay.Reviews.{ReviewDraft, ReviewRevision}
  alias ReviewRelay.Tenancy

  @doc """
  True when the user may work on the review: admins always; nobody but admins while it awaits approval; editors only
  when it is assigned to them. `user` is a `%ReviewRelay.Accounts.User{}` or a `%ReviewRelay.Actor{}`.
  """
  def user_can_work_on_review?(_tenant_id, user, review) do
    {id, role, enabled} = identity(user)

    cond do
      not enabled -> false
      role == "admin" -> true
      review.status == "awaiting_approval" -> false
      true -> role == "editor" and review.assigned_user_id == id
    end
  end

  defp identity(%ReviewRelay.Actor{user: %User{} = user}), do: identity(user)
  defp identity(%ReviewRelay.Actor{user_id: id, role: role}), do: {id, role, true}
  defp identity(%User{id: id, role: role, enabled: enabled}), do: {id, role, enabled}
  defp identity(%{id: id, role: role} = user), do: {id, role, Map.get(user, :enabled, true)}
  defp identity(_), do: {nil, nil, false}

  @doc """
  nil when the draft is current, otherwise `:review_edited` (the reviewer changed the review after the draft was
  written) or `:newer_draft_submitted` (another response was submitted after it). Used by publish paths without an
  edit version (Telegram buttons, Slack/Teams approve).
  """
  def draft_stale_reason(tenant_id, review, draft) do
    opts = Tenancy.system_opts(tenant_id)
    review_id = review_id(review, draft)
    created_at = draft.created_at
    draft_id = draft.id

    edited? =
      ReviewRevision
      |> Ash.Query.filter(review_id == ^review_id and detected_at > ^created_at)
      |> Ash.exists?(opts)

    cond do
      edited? ->
        :review_edited

      ReviewDraft
      |> Ash.Query.filter(
        review_id == ^review_id and id != ^draft_id and status == "submitted" and updated_at > ^created_at
      )
      |> Ash.exists?(opts) ->
        :newer_draft_submitted

      true ->
        nil
    end
  end

  defp review_id(%{id: id}, _draft) when is_binary(id), do: id
  defp review_id(_review, %{review_id: id}), do: id

  @doc "Next version number for a new draft of the review (manual-input and consumed rows do not count)."
  def next_draft_version(tenant_id, review_id) do
    ReviewDraft
    |> Ash.Query.filter(review_id == ^review_id and status not in ["manual_input", "consumed"])
    |> Ash.max(:version_number, Tenancy.system_opts(tenant_id))
    |> case do
      {:ok, nil} -> 1
      {:ok, max} -> max + 1
      _ -> 1
    end
  end

  @doc "Enabled editors/admins with access to the app (assignment candidates), sorted by display name."
  def assignable_users(tenant_id, app_id) do
    tenant_id
    |> enabled_users()
    |> Enum.filter(&(&1.role != "viewer" and Access.user_can_access_app?(tenant_id, &1, app_id)))
  end

  @doc "Enabled users with access to the app (mention candidates, notification recipients)."
  def users_for_app(tenant_id, app_id) do
    tenant_id
    |> enabled_users()
    |> Enum.filter(&Access.user_can_access_app?(tenant_id, &1, app_id))
  end

  defp enabled_users(tenant_id) do
    User
    |> Ash.Query.filter(enabled == true)
    |> Ash.Query.sort(display_name: :asc)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
  end
end
