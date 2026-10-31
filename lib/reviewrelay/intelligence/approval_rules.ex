defmodule ReviewRelay.Intelligence.ApprovalRules do
  @moduledoc """
  The approval-rules section of `/intelligence/automation` (`saveApprovalPolicy` / `deleteApprovalPolicy` of
  `src/lib/approval-policies.ts`). Rows, validation, normalization and the `approval_policy.*` audit events belong to
  Notifications (`ReviewRelay.Notifications.ApprovalPolicies.save/2`, `delete/2` → `ApprovalPolicy :save/:edit/:remove`);
  this module only adapts the page's input.
  """

  alias ReviewRelay.Actor
  alias ReviewRelay.Intelligence.Util
  alias ReviewRelay.Notifications.{ApprovalPolicies, ApprovalPolicy}

  @doc "Policies ordered by priority order and name."
  def list(tenant_id, actor \\ nil) do
    ApprovalPolicy
    |> Ash.Query.sort(priority_order: :asc, name: :asc)
    |> Ash.read!(Util.ash_opts(tenant_id, actor))
  end

  @doc "Creates or updates a policy. Returns `{:ok, id}` or `{:error, %UserError{}}`."
  def save(tenant_id, input, %Actor{tenant_id: tenant_id} = actor), do: ApprovalPolicies.save(actor, input)

  @doc "Deletes a policy (no-op when it does not exist)."
  def delete(tenant_id, id, %Actor{tenant_id: tenant_id} = actor) do
    case ApprovalPolicies.delete(actor, id) do
      :ok -> :ok
      {:error, error} -> {:error, ReviewRelay.Notifications.InvalidInput.to_user_error(error)}
    end
  end
end
