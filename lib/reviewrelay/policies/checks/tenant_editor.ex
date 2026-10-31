defmodule ReviewRelay.Policies.Checks.TenantEditor do
  @moduledoc "Actor is an admin or editor of the queried tenant."
  use Ash.Policy.SimpleCheck

  @impl true
  def describe(_), do: "actor is an admin or editor of the queried tenant"

  @impl true
  def match?(actor, context, _opts),
    do: ReviewRelay.Policies.same_tenant?(actor, context) and ReviewRelay.Actor.editor?(actor)
end
