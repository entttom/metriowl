defmodule ReviewRelay.Sales.Apple.SubscriptionEventReport do
  @moduledoc """
  Parser of the Sales and Trends report `SUBSCRIPTION_EVENT` / `SUMMARY` / `DAILY` (version `1_3`; pure).

  Columns by header name. Required: `Event Date`, `Event`, `App Apple ID`, `Subscription Apple ID`, `Country`,
  `Quantity`. Used when present: `Subscription Name`, `Standard Subscription Duration`, `Subscription Offer Type`,
  `Device`, `Cancellation Reason`. Further known columns (offer, marketing opt-in, preserved pricing, proceeds reason,
  consecutive paid periods, original start date, client, state, previous subscription, days before canceling,
  days canceled) only take part in the `row_key`, so rows that differ in them stay separate rows.

  Row maps: `event_date`, `event` (text as delivered, e.g. `"Renew"`, `"Cancel"`, `"Subscribe"`),
  `app_apple_id`, `subscription_apple_id`, `subscription_name`, `duration`, `offer_type`, `country_code`, `device`,
  `cancellation_reason`, `quantity` (integer) and `row_key`. The key is SHA-256 over `"subevent:v1"`, the report day
  and every dimension listed above except the quantity; rows with an equal key are summed.
  """

  alias ReviewRelay.Sales.Apple.TSV

  @required ["event date", "event", "app apple id", "subscription apple id", "country", "quantity"]

  @key_columns [
    "event",
    "app apple id",
    "subscription apple id",
    "subscription group id",
    "standard subscription duration",
    "promotional offer id",
    "promotional offer name",
    "subscription offer type",
    "subscription offer duration",
    "marketing opt in",
    "marketing opt in duration",
    "preserved pricing",
    "proceeds reason",
    "consecutive paid periods",
    "original start date",
    "client",
    "device",
    "state",
    "country",
    "previous subscription apple id",
    "days before canceling",
    "cancellation reason",
    "days canceled"
  ]

  @doc "Parses the report of `report_date`."
  @spec parse(binary(), Date.t()) :: {:ok, %{rows: [map()], raw_rows: non_neg_integer()}} | {:error, TSV.invalid()}
  def parse(body, %Date{} = report_date) do
    with {:ok, %{headers: headers, rows: rows}} <- TSV.parse(body),
         :ok <- TSV.require_columns(headers, @required),
         {:ok, parsed} <- TSV.map_rows(rows, &row(&1, report_date)) do
      merged = TSV.merge_by_key(parsed, & &1.row_key, &%{&1 | quantity: &1.quantity + &2.quantity})
      {:ok, %{rows: merged, raw_rows: length(parsed)}}
    end
  end

  defp row(raw, report_date) do
    with {:ok, event_date} <- TSV.date(raw, "event date"),
         {:ok, quantity} <- TSV.int(raw, "quantity"),
         {:ok, event} <- required(raw, "event"),
         {:ok, app} <- required(raw, "app apple id"),
         {:ok, subscription} <- required(raw, "subscription apple id") do
      {:ok,
       %{
         event_date: event_date,
         event: event,
         app_apple_id: app,
         subscription_apple_id: subscription,
         subscription_name: TSV.text(raw, "subscription name"),
         duration: TSV.text(raw, "standard subscription duration"),
         offer_type: TSV.text(raw, "subscription offer type"),
         country_code: raw |> TSV.text("country") |> upcase(),
         device: TSV.text(raw, "device"),
         cancellation_reason: TSV.text(raw, "cancellation reason"),
         quantity: quantity,
         row_key: TSV.key("subevent:v1", [report_date, event_date | Enum.map(@key_columns, &TSV.text(raw, &1))])
       }}
    end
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
