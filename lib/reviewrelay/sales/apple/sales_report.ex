defmodule ReviewRelay.Sales.Apple.SalesReport do
  @moduledoc """
  Parser of the Sales and Trends report `SALES` / `SUMMARY` / `DAILY` (pure, no database, no HTTP).

  Columns are read **by header name** (any order, extra columns ignored); the required columns are `SKU`, `Units`,
  `Developer Proceeds`, `Begin Date`, `End Date`, `Customer Currency`, `Country Code`, `Currency of Proceeds`,
  `Apple Identifier`, `Customer Price` and `Product Type Identifier`. A missing required column, a non-numeric
  number, an invalid date or currency code or a malformed row fails the **whole** report; nothing is partially used.

  ## Normalised rows

  Every row is a map with `sku`, `title`, `version`, `product_type_identifier`, `units` (negative = refund),
  `developer_proceeds` and `customer_price` (**per unit**, `Decimal`, `nil` when blank), `proceeds_total`
  (`units * developer_proceeds`) and `customer_total` (`units * customer_price`), `begin_date`, `end_date`,
  `customer_currency`, `proceeds_currency` (upper case, `nil` when blank), `country_code`, `apple_identifier`,
  `parent_identifier`, `promo_code`, `subscription` (`"new"`, `"renew"` or `nil`), `period`, `category`, `device`,
  `supported_platforms`, `proceeds_reason`, `preserved_pricing` (boolean), `client`, `order_type` and `row_key`.

  ## `row_key` (stable, documented)

  SHA-256 (hex) over the report day and all natural dimensions in this order, separated by `0x1F`, numbers
  normalised (`0.70` and `0.7` are the same): report day, begin date, end date, SKU, Apple Identifier, Parent
  Identifier, Product Type Identifier, Version, Country Code, Customer Currency, Currency of Proceeds, Customer Price,
  Developer Proceeds, Promo Code, Subscription, Period, Category, Device, Supported Platforms, Proceeds Reason,
  Preserved Pricing, Client, Order Type and the sign of the units (`sale` or `refund`), prefixed with `"sales:v1"`.
  A sale and a refund with otherwise identical dimensions are therefore two rows (gross and refund units stay
  separable). Units, title, developer name, provider and `CMB` are **not** part of the key. Rows that share a key inside one report are summed (units and totals) into one row:
  that is what Apple's aggregation means, and it keeps the unique index `[:source_id, :row_key]` safe.
  """

  alias ReviewRelay.Sales.Apple.TSV

  @required [
    "sku",
    "units",
    "developer proceeds",
    "begin date",
    "end date",
    "customer currency",
    "country code",
    "currency of proceeds",
    "apple identifier",
    "customer price",
    "product type identifier"
  ]

  @type row :: %{required(atom()) => term()}

  @doc "Required column names (normalised)."
  @spec required_columns() :: [String.t()]
  def required_columns, do: @required

  @doc "Parses the report of `report_date`. `{:ok, %{rows: [row], raw_rows: n}}` or `{:error, {:invalid_report, detail}}`."
  @spec parse(binary(), Date.t()) :: {:ok, %{rows: [row()], raw_rows: non_neg_integer()}} | {:error, TSV.invalid()}
  def parse(body, %Date{} = report_date) do
    with {:ok, %{headers: headers, rows: rows}} <- TSV.parse(body),
         :ok <- TSV.require_columns(headers, @required),
         {:ok, parsed} <- TSV.map_rows(rows, &row(&1, report_date)) do
      {:ok, %{rows: merge(parsed), raw_rows: length(parsed)}}
    end
  end

  defp row(raw, report_date) do
    with {:ok, units} <- TSV.int(raw, "units"),
         {:ok, proceeds} <- TSV.decimal(raw, "developer proceeds"),
         {:ok, price} <- TSV.decimal(raw, "customer price"),
         {:ok, begin_date} <- TSV.date(raw, "begin date"),
         {:ok, end_date} <- TSV.date(raw, "end date"),
         {:ok, customer_currency} <- TSV.currency(raw, "customer currency"),
         {:ok, proceeds_currency} <- TSV.currency(raw, "currency of proceeds"),
         {:ok, sku} <- required_text(raw, "sku") do
      row = %{
        sku: sku,
        title: TSV.text(raw, "title"),
        version: TSV.text(raw, "version"),
        product_type_identifier: TSV.text(raw, "product type identifier"),
        units: units,
        developer_proceeds: proceeds,
        customer_price: price,
        begin_date: begin_date,
        end_date: end_date,
        customer_currency: customer_currency,
        proceeds_currency: free_currency(proceeds_currency, proceeds, price),
        country_code: raw |> TSV.text("country code") |> upcase(),
        apple_identifier: TSV.text(raw, "apple identifier"),
        parent_identifier: TSV.text(raw, "parent identifier"),
        promo_code: TSV.text(raw, "promo code"),
        subscription: subscription(TSV.text(raw, "subscription")),
        period: TSV.text(raw, "period"),
        category: TSV.text(raw, "category"),
        device: TSV.text(raw, "device"),
        supported_platforms: TSV.text(raw, "supported platforms"),
        proceeds_reason: TSV.text(raw, "proceeds reason"),
        preserved_pricing: preserved?(TSV.text(raw, "preserved pricing")),
        client: TSV.text(raw, "client"),
        order_type: TSV.text(raw, "order type")
      }

      {:ok, row |> Map.put(:row_key, row_key(row, report_date)) |> totals()}
    end
  end

  # A row without any price and proceeds is free: it carries no money, so it must not look like a sale (units sold use
  # the currency of proceeds as the "paid" marker), even when Apple fills the currency column for free apps.
  defp free_currency(currency, proceeds, price) do
    if zero?(proceeds) and zero?(price), do: nil, else: currency
  end

  defp zero?(nil), do: true
  defp zero?(%Decimal{} = amount), do: Decimal.eq?(amount, 0)

  defp required_text(raw, column) do
    case TSV.text(raw, column) do
      nil -> {:error, {:invalid_report, "empty value in column #{column}"}}
      value -> {:ok, value}
    end
  end

  defp upcase(nil), do: nil
  defp upcase(value), do: String.upcase(value)

  defp subscription(nil), do: nil

  defp subscription(value) do
    case value |> String.downcase() |> String.slice(0, 5) do
      "new" -> "new"
      "renew" -> "renew"
      _ -> nil
    end
  end

  defp preserved?(nil), do: false
  defp preserved?(value), do: String.downcase(value) in ["y", "yes", "true", "1"]

  defp row_key(row, report_date) do
    TSV.key("sales:v1", [
      report_date,
      row.begin_date,
      row.end_date,
      row.sku,
      row.apple_identifier,
      row.parent_identifier,
      row.product_type_identifier,
      row.version,
      row.country_code,
      row.customer_currency,
      row.proceeds_currency,
      row.customer_price,
      row.developer_proceeds,
      row.promo_code,
      row.subscription,
      row.period,
      row.category,
      row.device,
      row.supported_platforms,
      row.proceeds_reason,
      row.preserved_pricing,
      row.client,
      row.order_type,
      sign(row.units)
    ])
  end

  # Sales and refunds with identical dimensions stay separate rows: gross units and refund units must be told apart.
  defp sign(units) when units < 0, do: "refund"
  defp sign(_units), do: "sale"

  defp totals(row) do
    row
    |> Map.put(:proceeds_total, multiply(row.units, row.developer_proceeds))
    |> Map.put(:customer_total, multiply(row.units, row.customer_price))
  end

  defp multiply(_units, nil), do: nil
  defp multiply(units, amount), do: Decimal.mult(Decimal.new(units), amount)

  # Rows with an equal key are one aggregated Apple row: sum units and totals, keep the first row's other fields.
  defp merge(rows) do
    TSV.merge_by_key(rows, & &1.row_key, fn first, row -> totals(%{first | units: first.units + row.units}) end)
  end
end
