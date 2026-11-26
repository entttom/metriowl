defmodule MetriOwl.Policies.Checks.TenantEditor do
  @moduledoc "Actor is an admin or editor of the queried tenant."
  use Ash.Policy.SimpleCheck

  @impl true
  def describe(_), do: "actor is an admin or editor of the queried tenant"

  @impl true
  def match?(actor, context, _opts),
    do: MetriOwl.Policies.same_tenant?(actor, context) and MetriOwl.Actor.editor?(actor)
end
