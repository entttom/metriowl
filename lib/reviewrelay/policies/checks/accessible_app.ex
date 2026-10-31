defmodule ReviewRelay.Policies.Checks.AccessibleApp do
  @moduledoc """
  Filter check: rows whose `app_id` (or the attribute given as `attribute:`) is an app the actor may access.
  Admins and users with `access_all_apps` see every app (`app_ids: :all`).

      authorize_if {ReviewRelay.Policies.Checks.AccessibleApp, attribute: :app_id}
  """
  use Ash.Policy.FilterCheck

  @impl true
  def describe(opts), do: "#{opts[:attribute] || :app_id} is accessible to the actor"

  @impl true
  def filter(%ReviewRelay.Actor{app_ids: :all}, _context, _opts), do: true

  def filter(%ReviewRelay.Actor{app_ids: ids}, _context, opts) when is_list(ids) do
    attribute = opts[:attribute] || :app_id
    Ash.Expr.expr(^ref(attribute) in ^ids)
  end

  def filter(_actor, _context, _opts), do: false
end
