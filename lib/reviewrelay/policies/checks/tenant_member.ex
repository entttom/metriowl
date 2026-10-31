defmodule ReviewRelay.Policies.Checks.TenantMember do
  @moduledoc """
  Actor is a user (or API token) of exactly the tenant the query runs in.

  The tenant of the query is the Postgres schema (`tenant_<id>`); the actor carries its own tenant id. A mismatch
  forbids, so passing another tenant's schema can never leak data across tenants.
  """
  use Ash.Policy.SimpleCheck

  @impl true
  def describe(_), do: "actor belongs to the queried tenant"

  @impl true
  def match?(actor, context, _opts), do: ReviewRelay.Policies.same_tenant?(actor, context)
end
