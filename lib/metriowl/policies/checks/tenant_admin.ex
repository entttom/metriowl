defmodule MetriOwl.Policies.Checks.TenantAdmin do
  @moduledoc "Actor is an admin of the queried tenant."
  use Ash.Policy.SimpleCheck

  @impl true
  def describe(_), do: "actor is an admin of the queried tenant"

  @impl true
  def match?(actor, context, _opts),
    do: MetriOwl.Policies.same_tenant?(actor, context) and MetriOwl.Actor.admin?(actor)
end
