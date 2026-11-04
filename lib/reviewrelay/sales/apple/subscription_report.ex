defmodule ReviewRelay.Sales.Apple.SubscriptionReport do
  @moduledoc """
  Parser of the Sales and Trends report `SUBSCRIPTION` / `SUMMARY` / `DAILY` (version `1_3`): the **state** of the
  subscriber base on a day (pure).

  Required columns: `App Apple ID`, `Subscription Apple ID`, `Country`, `Subscribers`. Counts that are used when the
  column exists (a missing count column counts as `0`, a blank cell too; the value is a count of subscriptions, not
  money):

  * `active_standard` – `Active Standard Price Subscriptions`
  * `active_intro` – sum of the three `Active ... Introductory Offer Subscriptions` columns
  * `active_promo` – sum of `Free Trial Offer`, `Pay Up Front Offer` and `Pay As You Go Offer Subscriptions`
  * `billing_retry` – `Billing Retry`, `grace_period` – `Grace Period`, `subscribers` – `Subscribers`

  Rows are aggregated per `(app, subscription, country)` (the report has one row per price/offer/client; money columns
  are ignored on purpose). `row_key` = SHA-256 over `"substate:v1"`, report day, App Apple ID, Subscription Apple ID
  and country.
  """

  alias ReviewRelay.Sales.Apple.TSV

  @required ["app apple id", "subscription apple id", "country", "subscribers"]

  @intro [
    "active free trial introductory offer subscriptions",
    "active pay up front introductory offer subscriptions",
    "active pay as you go introductory offer subscriptions"
  ]
  @promo ["free trial offer subscriptions", "pay up front offer subscriptions", "pay as you go offer subscriptions"]
  @counters [:active_standard, :active_intro, :active_promo, :billing_retry, :grace_period, :subscribers]

  @doc "Parses the state report of `report_date`."
  @spec parse(binary(), Date.t()) :: {:ok, %{rows: [map()], raw_rows: non_neg_integer()}} | {:error, TSV.invalid()}
  def parse(body, %Date{} = report_date) do
    with {:ok, %{headers: headers, rows: rows}} <- TSV.parse(body),
         :ok <- TSV.require_columns(headers, @required),
         {:ok, parsed} <- TSV.map_rows(rows, &row(&1, report_date)) do
      merged = TSV.merge_by_key(parsed, & &1.row_key, &add/2)
      {:ok, %{rows: merged, raw_rows: length(parsed)}}
    end
  end

  defp row(raw, report_date) do
    with {:ok, standard} <- count(raw, ["active standard price subscriptions"]),
         {:ok, intro} <- count(raw, @intro),
         {:ok, promo} <- count(raw, @promo),
         {:ok, retry} <- count(raw, ["billing retry"]),
         {:ok, grace} <- count(raw, ["grace period"]),
         {:ok, subscribers} <- count(raw, ["subscribers"]),
         {:ok, app} <- required(raw, "app apple id"),
         {:ok, subscription} <- required(raw, "subscription apple id") do
      country = raw |> TSV.text("country") |> upcase()

      {:ok,
       %{
         app_apple_id: app,
         subscription_apple_id: subscription,
         subscription_name: TSV.text(raw, "subscription name"),
         country_code: country,
         active_standard: standard,
         active_intro: intro,
         active_promo: promo,
         billing_retry: retry,
         grace_period: grace,
         subscribers: subscribers,
         row_key: TSV.key("substate:v1", [report_date, app, subscription, country])
       }}
    end
  end

  defp count(raw, columns) do
    Enum.reduce_while(columns, {:ok, 0}, fn column, {:ok, sum} ->
      case TSV.int(raw, column, blank: 0) do
        {:ok, value} -> {:cont, {:ok, sum + value}}
        error -> {:halt, error}
      end
    end)
  end

  defp add(first, row) do
    Enum.reduce(@counters, first, fn field, acc -> Map.update!(acc, field, &(&1 + Map.fetch!(row, field))) end)
  end

  defp required(raw, column) do
    case TSV.text(raw, column) do
      nil -> {:error, {:invalid_report, "empty value in column #{column}"}}
      value -> {:ok, value}
    end
  end

  defp upcase(nil), do: nil
  defp upcase(value), do: String.upcase(value)
end
