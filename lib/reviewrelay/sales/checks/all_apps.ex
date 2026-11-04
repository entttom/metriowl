defmodule ReviewRelay.Sales.Checks.AllApps do
  @moduledoc """
  Actor may access every app of the tenant (`app_ids == :all`: admins and users with `access_all_apps`).

  Used for data that cannot be split by app, such as Finance reports (payouts are per vendor, not per app).
  """
  use Ash.Policy.SimpleCheck

  @impl true
  def describe(_), do: "actor may access all apps"

  @impl true
  def match?(%ReviewRelay.Actor{app_ids: :all} = actor, _context, _opts), do: ReviewRelay.Actor.tenant_member?(actor)
  def match?(_actor, _context, _opts), do: false
end
