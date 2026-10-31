defmodule ReviewRelay.Policies.Checks.ServerAdmin do
  @moduledoc "Actor is a server administrator. Server administrators never reach tenant data."
  use Ash.Policy.SimpleCheck

  @impl true
  def describe(_), do: "actor is a server administrator"

  @impl true
  def match?(actor, _context, _opts), do: ReviewRelay.Actor.server_admin?(actor)
end
