defmodule ReviewRelay.Policies.Checks.TenantAdmin do
  @moduledoc "Actor is an admin of the queried tenant."
  use Ash.Policy.SimpleCheck

  @impl true
  def describe(_), do: "actor is an admin of the queried tenant"

  @impl true
  def match?(actor, context, _opts),
    do: ReviewRelay.Policies.same_tenant?(actor, context) and ReviewRelay.Actor.admin?(actor)
end
