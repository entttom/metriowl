defmodule ReviewRelay.Intelligence.Checks.AppAccess do
  @moduledoc """
  Filter check for intelligence rows whose app is reached through an attribute or a to-one relationship path.

      authorize_if {ReviewRelay.Intelligence.Checks.AppAccess, path: [:incident]}
      authorize_if {ReviewRelay.Intelligence.Checks.AppAccess, attribute: :app_id, allow_nil: true}

  Options: `:path` (relationship path, default `[]`), `:attribute` (default `:app_id`) and `:allow_nil` – whether rows without
  an app are visible to restricted users (`true`, e.g. workspace-wide triage rules) or only to users who see every
  app (`false`, default; app-less feedback is admin-only like in the Node.js version).
  """
  use Ash.Policy.FilterCheck

  @impl true
  def describe(opts) do
    path = Enum.map_join(opts[:path] || [], "", &"#{&1}.")
    "#{path}#{opts[:attribute] || :app_id} is accessible to the actor"
  end

  @impl true
  def filter(%ReviewRelay.Actor{app_ids: :all}, _context, _opts), do: true

  def filter(%ReviewRelay.Actor{app_ids: ids}, _context, opts) when is_list(ids) do
    ref = Ash.Expr.ref(opts[:path] || [], opts[:attribute] || :app_id)

    if opts[:allow_nil] == true do
      Ash.Expr.expr(is_nil(^ref) or ^ref in ^ids)
    else
      Ash.Expr.expr(^ref in ^ids)
    end
  end

  def filter(_actor, _context, _opts), do: false
end
