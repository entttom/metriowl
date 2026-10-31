defmodule ReviewRelay.Policies do
  @moduledoc "Shared helpers for the policy checks in `ReviewRelay.Policies.Checks`."

  alias ReviewRelay.Actor

  @doc "True when the actor is a member of the tenant whose schema the query runs in."
  def same_tenant?(%Actor{} = actor, context) do
    Actor.tenant_member?(actor) and
      ReviewRelay.Tenancy.prefix(actor.tenant_id) == query_tenant(context)
  end

  def same_tenant?(_actor, _context), do: false

  defp query_tenant(%{subject: %{tenant: tenant}}) when is_binary(tenant), do: tenant
  defp query_tenant(%{query: %{tenant: tenant}}) when is_binary(tenant), do: tenant
  defp query_tenant(%{changeset: %{tenant: tenant}}) when is_binary(tenant), do: tenant
  defp query_tenant(%{action_input: %{tenant: tenant}}) when is_binary(tenant), do: tenant
  defp query_tenant(_), do: nil
end
