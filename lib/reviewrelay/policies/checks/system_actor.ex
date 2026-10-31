defmodule ReviewRelay.Policies.Checks.SystemActor do
  @moduledoc "Background jobs, provisioning and the importer act as the system actor."
  use Ash.Policy.SimpleCheck

  @impl true
  def describe(_), do: "actor is the system"

  @impl true
  def match?(actor, _context, _opts), do: ReviewRelay.Actor.system?(actor)
end
