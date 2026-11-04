defmodule ReviewRelay.Sales.Aggregates do
  @moduledoc """
  Rebuilds the historical aggregation `SalesDaily` from `SalesFact` rows. **Owner: Apple agent (2).** Called by the
  importer inside the replace-by-day transaction, and by repair/resync tooling.

  ## Contract

  * `rebuild/3` recomputes, for each given Pacific report day of the source, the rows of `sales_daily` grouped by
    `(app_id, report_date, country_code, platform, kind, proceeds_currency, customer_currency)`: `units` (net), `gross_units` (positive
    units), `refund_units` (absolute value of negative units), `transactions` (fact rows), `proceeds` (net sum of
    `proceeds_total`), `refund_proceeds` (absolute value of the negative part), `customer_total` (net).
  * `kind` is `sales_facts.product_kind` (`ProductKinds.classify/1` of the product type identifier at import time);
    `platform` is `ProductKinds.platform/2` (stored on the fact); `proceeds_currency` is `""` when the row has none.
    Facts without `app_id` are not aggregated ("nicht zugeordnet" stays in `sales_facts` only).
  * **Currencies are never mixed.** `proceeds` and `refund_proceeds` are grouped by the currency of proceeds.
    `customer_total` is customer billing in the *customer's* currency. Apple pays the proceeds of some storefronts in
    another currency than the customer is billed in (e.g. billed in NGN, proceeds in USD), so the dimension
    `customer_currency` is `""` when the customer currency equals the currency of proceeds (the common case; `""`
    means "the currency of proceeds") and the customer currency otherwise: such rows become their own group, their
    `customer_total` is summed in the customer's currency and their proceeds still count under the currency of
    proceeds. (Before 2026-11 these rows were left out of `customer_total`; a resync of the days rebuilds them.)
    Free rows (no currency of proceeds) keep `customer_currency = ""`, contribute `0` money and keep their units.
  * **Google Play rows** (`platform: "android"`, see `Sales.Google.SalesReport`) carry no developer proceeds. Their
    daily rows therefore have `proceeds` and `refund_proceeds` = `NULL` (**unknown, never `0`**; a sum over `NULL`
    stays `NULL`), `proceeds_currency` = `""`, and `customer_total` = the net charged amount (incl. taxes) in the new
    dimension column `customer_currency` (one row per buyer currency).
  * Delete-then-insert per day inside one transaction: idempotent, a day that has no facts any more ends up with no rows
    (an empty day is *absence*, never a zero row).
  * Dates are `Date`s (Pacific report days), the list may be unsorted/duplicated.
  """

  alias ReviewRelay.Insights.SQL
  alias ReviewRelay.Repo

  @doc "Rebuilds `sales_daily` for `dates` of one source."
  @spec rebuild(String.t(), String.t(), [Date.t()]) :: :ok
  def rebuild(tenant_id, source_id, dates) do
    case dates |> List.wrap() |> Enum.uniq() |> Enum.sort(Date) do
      [] ->
        :ok

      days ->
        SQL.run(tenant_id, fn ->
          Repo.query!("DELETE FROM sales_daily WHERE source_id = $1 AND report_date = ANY($2)", [source_id, days])

          Repo.query!(
            """
            INSERT INTO sales_daily
              (source_id, app_id, report_date, country_code, platform, kind, proceeds_currency, customer_currency,
               units, gross_units, refund_units, transactions, proceeds, refund_proceeds, customer_total)
            SELECT source_id, app_id, report_date, COALESCE(country_code, ''), platform, product_kind,
                   COALESCE(proceeds_currency, ''),
                   CASE WHEN platform = 'android' THEN COALESCE(customer_currency, '')
                        WHEN proceeds_currency IS NULL OR customer_currency IS NULL
                             OR customer_currency = proceeds_currency THEN ''
                        ELSE customer_currency END,
                   SUM(units), SUM(GREATEST(units, 0)), SUM(GREATEST(-units, 0)), COUNT(*),
                   CASE WHEN platform = 'android'
                        THEN SUM(proceeds_total)
                        ELSE COALESCE(SUM(proceeds_total), 0) END,
                   CASE WHEN platform = 'android'
                        THEN -SUM(proceeds_total) FILTER (WHERE units < 0)
                        ELSE COALESCE(-SUM(proceeds_total) FILTER (WHERE units < 0), 0) END,
                   CASE WHEN platform = 'android'
                        THEN SUM(customer_total)
                        ELSE COALESCE(SUM(customer_total), 0) END
            FROM sales_facts
            WHERE source_id = $1 AND report_date = ANY($2) AND app_id IS NOT NULL
            GROUP BY source_id, app_id, report_date, COALESCE(country_code, ''), platform, product_kind,
                     COALESCE(proceeds_currency, ''),
                     CASE WHEN platform = 'android' THEN COALESCE(customer_currency, '')
                        WHEN proceeds_currency IS NULL OR customer_currency IS NULL
                             OR customer_currency = proceeds_currency THEN ''
                        ELSE customer_currency END
            """,
            [source_id, days]
          )
        end)

        :ok
    end
  end
end
