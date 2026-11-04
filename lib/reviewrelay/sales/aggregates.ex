defmodule ReviewRelay.Sales.Aggregates do
  @moduledoc """
  Rebuilds the historical aggregation `SalesDaily` from `SalesFact` rows. **Owner: Apple agent (2).** Called by the
  importer inside the replace-by-day transaction, and by repair/resync tooling; stub does nothing.

  ## Contract

  * `rebuild/3` recomputes, for each given Pacific report day of the source, the rows of `sales_daily` grouped by
    `(app_id, report_date, country_code, platform, kind, proceeds_currency)`: `units` (net), `gross_units` (positive
    units), `refund_units` (absolute value of negative units), `transactions` (fact rows), `proceeds` (net sum of
    `proceeds_total`), `refund_proceeds` (absolute value of the negative part), `customer_total` (net).
  * `kind` is `ReviewRelay.Sales.ProductKinds.classify/1` of the product type identifier; `platform` is
    `ProductKinds.platform/2`; `proceeds_currency` is `""` when the row has none. Facts without `app_id` are not aggregated.
  * Delete-then-insert per day inside one transaction: idempotent, a day that has no facts any more ends up with no rows
    (an empty day is *absence*, never a zero row).
  * Dates are `Date`s (Pacific report days), the list may be unsorted/duplicated.
  """

  @doc "Rebuilds `sales_daily` for `dates` of one source. Stub: `:ok`."
  @spec rebuild(String.t(), String.t(), [Date.t()]) :: :ok
  def rebuild(_tenant_id, _source_id, _dates), do: :ok
end
