defmodule ReviewRelay.Insights.Checks.AccessibleApp do
  @moduledoc """
  Filter check for Insights resources: rows whose app (`attribute`, default `:app_id`, reached through the
  relationship `path`) is accessible to the actor. With `global: true` rows without an app (workspace-wide reports,
  facts and graph nodes) are visible as well.

      authorize_if {ReviewRelay.Insights.Checks.AccessibleApp, path: [:review]}
      authorize_if {ReviewRelay.Insights.Checks.AccessibleApp, global: true}
  """
  use Ash.Policy.FilterCheck

  @impl true
  def describe(opts) do
    path = Enum.map_join(opts[:path] || [], "", &"#{&1}.")
    "#{path}#{opts[:attribute] || :app_id} is accessible to the actor#{if opts[:global], do: " or empty", else: ""}"
  end

  @impl true
  def filter(%ReviewRelay.Actor{app_ids: :all}, _context, _opts), do: true

  def filter(%ReviewRelay.Actor{app_ids: ids}, _context, opts) when is_list(ids) do
    reference = Ash.Expr.ref(opts[:path] || [], opts[:attribute] || :app_id)

    if opts[:global],
      do: Ash.Expr.expr(is_nil(^reference) or ^reference in ^ids),
      else: Ash.Expr.expr(^reference in ^ids)
  end

  def filter(_actor, _context, _opts), do: false
end
