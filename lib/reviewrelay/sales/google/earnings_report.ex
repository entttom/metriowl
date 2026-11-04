defmodule ReviewRelay.Sales.Google.EarningsReport do
  @moduledoc """
  Parser of the Play Console **earnings report** (`earnings/earnings_YYYYMM_*.zip`: one CSV per month, one line per
  transaction: charge, refund, Google fee, tax ...). Pure. **Column names and values are UNVERIFIED against a live
  bucket** (support.google.com was not reachable); required columns are enforced strictly, everything else is optional.

  ## Columns (normalised header names, any order, extra columns ignored)

  Required: `Transaction Date`, `Transaction Type`, `Merchant Currency` and `Amount (Merchant Currency)`. Used when
  present: `Description` (the order number), `Transaction Time`, `Tax Type`, `Refund Type`, `Product Title`,
  `Product id`, `Product Type`, `Sku Id`, `Buyer Country`, `Buyer Currency`, `Amount (Buyer Currency)`,
  `Currency Conversion Rate`. Buyer state and postal code are never read.

  ## Lines (`sales_finance_lines`, `store: "google_play"`)

  * `fiscal_month` – calendar month (`YYYY-MM`) of the transaction date; Google's financial data is based on UTC
    (documented; UNVERIFIED for the transaction time column), nothing is shifted.
  * `region_code` – `"GP"` (Google Play, all regions together); `country_of_sale` = buyer country.
  * `transaction_type` – the type exactly as reported (trimmed): `Charge`, `Charge refund`, `Google fee`,
    `Google fee refund`, `Tax`, `Tax refund` ... Fees, taxes and refunds are **separate lines**, never netted.
  * `extended_partner_share` – the amount in the merchant currency **with the sign of the report**;
    `partner_share_currency` = merchant currency. `partner_share` (per unit) is `nil`.
  * `customer_price` / `customer_currency` – amount and currency in the buyer's currency (as reported).
  * `quantity` – `1` for `Charge`, `-1` for `Charge refund`, `0` for every other line (a fee or tax line is not a unit).
  * `sale_or_return` – `"R"` when the type contains "refund", else `"S"`.
  * `sku` = SKU ID (else Product ID); `apple_identifier` carries the Google **Product ID (package name)** for the app
    mapping; `product_type_identifier` = Google's Product Type.

  `row_key`: SHA-256 over `"gplay_earnings:v1"` and every field above, the order number (Description) and the n-th
  occurrence of identical lines.
  """

  alias ReviewRelay.Sales.Apple.TSV
  alias ReviewRelay.Sales.Google.CSV

  @required ["transaction date", "transaction type", "amount merchant currency", "merchant currency"]

  @type row :: %{required(atom()) => term()}

  @doc "Required column names (normalised)."
  @spec required_columns() :: [String.t()]
  def required_columns, do: @required

  @doc "Parses a CSV body. `{:ok, %{rows: [row], raw_rows: n}}` or `{:error, {:invalid_report, detail}}`."
  @spec parse(binary()) :: {:ok, %{rows: [row()], raw_rows: non_neg_integer()}} | {:error, TSV.invalid()}
  def parse(body) do
    with {:ok, %{headers: headers, rows: rows}} <- CSV.parse(body),
         :ok <- CSV.require_columns(headers, @required),
         {:ok, parsed} <- CSV.map_rows(rows, &row/1) do
      {:ok, %{rows: number_duplicates(parsed), raw_rows: length(parsed)}}
    end
  end

  defp row(raw) do
    with {:ok, date} <- CSV.date(raw, "transaction date"),
         {:ok, merchant_amount} <- amount(raw, "amount merchant currency"),
         {:ok, merchant_currency} <- currency(raw, "merchant currency"),
         {:ok, buyer_amount} <- CSV.money(raw, "amount buyer currency"),
         {:ok, buyer_currency} <- CSV.currency(raw, "buyer currency"),
         {:ok, rate} <- CSV.money(raw, "currency conversion rate"),
         {:ok, type} <- required_text(raw, "transaction type") do
      product_id = TSV.text(raw, "product id")

      base =
        TSV.key("gplay_earnings:v1", [
          TSV.text(raw, "description"),
          date,
          TSV.text(raw, "transaction time"),
          TSV.text(raw, "tax type"),
          type,
          TSV.text(raw, "refund type"),
          product_id,
          TSV.text(raw, "sku id"),
          raw |> TSV.text("buyer country") |> upcase(),
          buyer_currency,
          buyer_amount,
          merchant_currency,
          merchant_amount,
          rate
        ])

      {:ok,
       %{
         fiscal_month: Calendar.strftime(date, "%Y-%m"),
         start_date: date,
         end_date: date,
         sku: TSV.text(raw, "sku id") || product_id,
         apple_identifier: product_id,
         title: TSV.text(raw, "product title"),
         product_type_identifier: TSV.text(raw, "product type"),
         country_of_sale: raw |> TSV.text("buyer country") |> upcase(),
         quantity: quantity(type),
         partner_share: nil,
         extended_partner_share: merchant_amount,
         partner_share_currency: merchant_currency,
         sale_or_return: if(refund?(type), do: "R", else: "S"),
         customer_price: buyer_amount,
         customer_currency: buyer_currency,
         transaction_type: type,
         base_key: base
       }}
    end
  end

  defp amount(raw, column) do
    case CSV.money(raw, column) do
      {:ok, nil} -> {:error, {:invalid_report, "empty amount in column #{column}"}}
      other -> other
    end
  end

  defp currency(raw, column) do
    case CSV.currency(raw, column) do
      {:ok, nil} -> {:error, {:invalid_report, "empty currency in column #{column}"}}
      other -> other
    end
  end

  defp required_text(raw, column) do
    case TSV.text(raw, column) do
      nil -> {:error, {:invalid_report, "empty value in column #{column}"}}
      value -> {:ok, value}
    end
  end

  defp upcase(nil), do: nil
  defp upcase(value), do: String.upcase(value)

  defp refund?(type), do: type |> String.downcase() |> String.contains?("refund")

  @doc """
  Units of a transaction type: `1` for a charge, `-1` for a charge refund, `0` for every other line.

      iex> ReviewRelay.Sales.Google.EarningsReport.quantity("Charge")
      1
      iex> ReviewRelay.Sales.Google.EarningsReport.quantity("Charge refund")
      -1
      iex> ReviewRelay.Sales.Google.EarningsReport.quantity("Google fee")
      0
  """
  @spec quantity(String.t()) :: -1 | 0 | 1
  def quantity(type) do
    case type |> String.downcase() |> String.trim() do
      "charge" -> 1
      "charge refund" -> -1
      _ -> 0
    end
  end

  defp number_duplicates(rows) do
    {numbered, _} =
      Enum.map_reduce(rows, %{}, fn row, counts ->
        n = Map.get(counts, row.base_key, 0)
        key = TSV.key("gplay_earnings:n", [row.base_key, n])
        {row |> Map.delete(:base_key) |> Map.put(:row_key, key), Map.put(counts, row.base_key, n + 1)}
      end)

    numbered
  end
end
