defmodule Revadra.Notifications.ApprovalPolicies do
  @moduledoc """
  Approval decision (owner: Notifications, port of src/lib/approval-policies.ts).

  Contract stub created by the foundation (phase 1). The owning area replaces the bodies; other areas only call
  the documented functions.
  """

  @doc "Returns `%{required: boolean, policy_id: String.t() | nil, reason: String.t() | nil}` for publishing a draft."
  def decide(_tenant_id, _review, _draft, _actor_role), do: %{required: false, policy_id: nil, reason: nil}
end
