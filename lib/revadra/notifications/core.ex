defmodule Revadra.Notifications.Core do
  @moduledoc """
  Creating notifications (owner: Notifications, port of src/lib/notifications.ts).

  Contract stub created by the foundation (phase 1). The owning area replaces the bodies; other areas only call
  the documented functions.
  """

  @doc ~S"""
  Notify one user (`type` e.g. "assignment", "mention", "approval_required", "escalation"). Options: `:review_id`, `:app_id`, `:title`, `:body`, `:rating`.
  """
  def notify_user(_tenant_id, _user_id, _type, _opts \\ []), do: :ok

  @doc "Notify users mentioned with @username in a review note."
  def notify_mentions(_tenant_id, _review, _note, _author), do: :ok

  @doc "Notify the assignee of a review."
  def notify_assignment(_tenant_id, _review, _assignee_id, _actor), do: :ok

  @doc "Notify admins that a draft awaits approval."
  def notify_approval_required(_tenant_id, _review, _draft, _requested_by), do: :ok

  @doc "Notify that an AI draft is ready."
  def notify_draft_ready(_tenant_id, _review, _draft), do: :ok
end
