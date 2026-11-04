defmodule ReviewRelay.Sales.Checks.FinancialRows do
  @moduledoc """
  Filter check: actors without financial access only see rows with `financial == false` (the row's observed and
  baseline values are money). Actors with financial access see every row.

  Put it in its own policy so it is combined (AND) with the app-access filter:

      policy action_type(:read) do
        authorize_if ReviewRelay.Sales.Checks.FinancialRows
      end
  """
  use Ash.Policy.FilterCheck

  @impl true
  def describe(_), do: "row is not financial, or the actor may see financial data"

  @impl true
  def filter(actor, _context, _opts) do
    if ReviewRelay.Actor.financial?(actor), do: true, else: Ash.Expr.expr(financial == false)
  end
end
