defmodule ReviewRelay.Public.Checks.RelatedAppAccessible do
  @moduledoc """
  Filter check for rows that reach their app through a relationship path, e.g. a correlation via `[:review]` or a
  hand-off submission via `[:handoff, :review]`. Admins and users with `access_all_apps` see every app.

      authorize_if {ReviewRelay.Public.Checks.RelatedAppAccessible, path: [:review]}
  """
  use Ash.Policy.FilterCheck

  @impl true
  def describe(opts), do: "#{Enum.join(opts[:path] || [], ".")}.app_id is accessible to the actor"

  @impl true
  def filter(%ReviewRelay.Actor{app_ids: :all}, _context, _opts), do: true

  def filter(%ReviewRelay.Actor{app_ids: ids}, _context, opts) when is_list(ids) do
    path = Keyword.fetch!(opts, :path)
    Ash.Expr.expr(^Ash.Expr.ref(path, :app_id) in ^ids)
  end

  def filter(_actor, _context, _opts), do: false
end
