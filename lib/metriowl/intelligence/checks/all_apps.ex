defmodule MetriOwl.Intelligence.Checks.AllApps do
  @moduledoc "Actor sees every app (admins and users with access to all apps): workspace-wide data such as competitors."
  use Ash.Policy.SimpleCheck

  @impl true
  def describe(_), do: "actor can access every app"

  @impl true
  def match?(%MetriOwl.Actor{app_ids: :all} = actor, _context, _opts), do: MetriOwl.Actor.tenant_member?(actor)
  def match?(_actor, _context, _opts), do: false
end
