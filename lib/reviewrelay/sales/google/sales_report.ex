defmodule ReviewRelay.Sales.Google.SalesReport do
  @moduledoc """
  Parser of the Play Console **estimated sales report** (`sales/salesreport_YYYYMM.zip`, one CSV per month with one row
  per order charge or refund). Pure: no database, no HTTP. **Everything about the exact column names is based on the
  public report description and is UNVERIFIED against a live bucket** (support.google.com was not reachable while this
  was written); the parser is therefore strict about what it needs and tolerant about everything else.

  ## Columns (by normalised header name, any order, extra columns ignored)

  Required: `Order Number`, `Order Charged Date`, `Financial Status`, `Product ID`, `Charged Amount` and a currency
  column (`Currency of Sale`, alias `Sale Currency` or `Currency`). Used when present: `Order Charged Timestamp`,
  `Device Model`, `Product Title`, `Product Type`, `SKU ID`, `Item Price`, `Taxes Collected`, `Country of Buyer`. City,
  state and postal code of the buyer are **never read** (personal data, not needed). A missing required column, an
  invalid number, date or currency, or a malformed row refuses the **whole** report (nothing is partially used).

  ## Meaning of the values

  * `Order Charged Date` is the date of the order in **UTC** (documented by Google); it becomes `report_date`. Apple's
    report days are Pacific days, Google's sales days are UTC days; nothing is shifted.
  * `Charged Amount` = item price + taxes collected, in the buyer's currency (`Currency of Sale`); amounts can carry
    thousands separators. It is **customer billing**, not developer proceeds: Google's sales report contains **no
    developer proceeds**, so `developer_proceeds`, `proceeds_total` and `proceeds_currency` stay `nil` (unknown, never 0).
  * `Financial Status`: `Charged` is one unit sold (`units: 1`); `Refund` / `Chargeback` (any status containing
    "refund" or "charged back"/"chargeback") is one unit refunded (`units: -1`, `customer_total` negative, whatever the
    sign in the file). Any other status (declined, pending ...) is **skipped** and counted in `skipped`. A *partial*
    refund also arrives as a refund row (one refunded unit with a smaller amount): refund units can therefore be higher
    than really refunded units (documented limitation, UNVERIFIED how Google marks partial refunds).
  * `Product Type` decides `product_kind`: contains "sub" -> `"subscription"`; "inapp", "in app", "iap", "managed",
    "consumable" -> `"iap"`; "app", "paid app", "application", "game" -> `"download"` (a paid app purchase; free
    installs are not part of the sales report); anything else or a missing column -> `"other"`.
  * A **subscription** order number carries the renewal counter after two dots (`GPA.1234-5678-9012-34567..0` is the
    first renewal); with `..<n>` the row is `subscription: "renew"`, otherwise `"new"`. Other kinds have `nil`.
    (Derived from the documented order number format, UNVERIFIED.)

  ## Rows

  A row is a map with `sku` (SKU ID, else Product ID), `parent_identifier` (Product ID = the package name),
  `title`, `product_type_identifier` (the raw Product Type), `product_kind`, `units`, `customer_price` (per unit, the
  absolute charged amount), `customer_total` (`units * customer_price`), `customer_currency`, `country_code` (buyer
  country, upper case), `device` (device model), `subscription`, `report_date`, `begin_date`, `end_date`, `platform`
  (`"android"`), `developer_proceeds`/`proceeds_total`/`proceeds_currency` (`nil`) and `row_key`. The order number is
  part of `row_key` only and is not stored.

  ## `row_key`

  SHA-256 over `"gplay_sales:v1"`, order number, direction (`sale`/`refund`), date, timestamp, product ID, SKU ID,
  currency, charged amount, item price, taxes and country, plus the **occurrence number** of identical rows in the file
  (so two identical rows are two rows, deterministically).
  """

  alias ReviewRelay.Sales.Apple.TSV
  alias ReviewRelay.Sales.Google.CSV

  @required ["order number", "order charged date", "financial status", "product id", "charged amount"]
  @currency_columns ["currency of sale", "sale currency", "currency"]

  @type row :: %{required(atom()) => term()}

  @doc "Required column names (normalised); the currency column has the aliases of `currency_columns/0`."
  @spec required_columns() :: [String.t()]
  def required_columns, do: @required

  @doc "Accepted names of the currency column."
  @spec currency_columns() :: [String.t()]
  def currency_columns, do: @currency_columns

  @doc """
  Parses a CSV body (any supported encoding). `{:ok, %{rows: [row], raw_rows: n, skipped: k}}` or
  `{:error, {:invalid_report, detail}}`.
  """
  @spec parse(binary()) ::
          {:ok, %{rows: [row()], raw_rows: non_neg_integer(), skipped: non_neg_integer()}} | {:error, TSV.invalid()}
  def parse(body) do
    with {:ok, %{headers: headers, rows: rows}} <- CSV.parse(body),
         :ok <- CSV.require_columns(headers, @required),
         {:ok, currency_column} <- currency_column(headers),
         {:ok, parsed} <- CSV.map_rows(rows, &row(&1, currency_column)) do
      kept = Enum.reject(parsed, &(&1 == :skip))
      {:ok, %{rows: number_duplicates(kept), raw_rows: length(parsed), skipped: length(parsed) - length(kept)}}
    end
  end

  defp currency_column(headers) do
    case Enum.find(@currency_columns, &(&1 in headers)) do
      nil -> {:error, {:invalid_report, "missing column currency of sale"}}
      column -> {:ok, column}
    end
  end

  defp row(raw, currency_column) do
    with {:ok, date} <- CSV.date(raw, "order charged date"),
         {:ok, charged} <- amount(raw, "charged amount"),
         {:ok, item_price} <- CSV.money(raw, "item price"),
         {:ok, taxes} <- CSV.money(raw, "taxes collected"),
         {:ok, currency} <- currency(raw, currency_column),
         {:ok, order} <- required_text(raw, "order number"),
         {:ok, product_id} <- required_text(raw, "product id") do
      case direction(TSV.text(raw, "financial status")) do
        :ignore -> {:ok, :skip}
        direction -> {:ok, build(raw, direction, date, charged, item_price, taxes, currency, order, product_id)}
      end
    end
  end

  defp build(raw, direction, date, charged, item_price, taxes, currency, order, product_id) do
    units = if direction == :sale, do: 1, else: -1
    price = Decimal.abs(charged)
    sku = TSV.text(raw, "sku id") || product_id
    product_type = TSV.text(raw, "product type")
    kind = product_kind(product_type)
    country = raw |> TSV.text("country of buyer") |> upcase()

    base =
      TSV.key("gplay_sales:v1", [
        order,
        direction,
        date,
        TSV.text(raw, "order charged timestamp"),
        product_id,
        sku,
        currency,
        charged,
        item_price,
        taxes,
        country
      ])

    %{
      sku: sku,
      parent_identifier: product_id,
      apple_identifier: nil,
      title: TSV.text(raw, "product title"),
      version: nil,
      product_type_identifier: product_type,
      product_kind: kind,
      units: units,
      developer_proceeds: nil,
      proceeds_currency: nil,
      proceeds_total: nil,
      customer_price: price,
      customer_total: Decimal.mult(Decimal.new(units), price),
      customer_currency: currency,
      country_code: country,
      device: TSV.text(raw, "device model"),
      supported_platforms: "android",
      platform: "android",
      subscription: subscription(kind, order),
      period: nil,
      category: nil,
      proceeds_reason: nil,
      preserved_pricing: false,
      client: nil,
      order_type: nil,
      promo_code: nil,
      report_date: date,
      begin_date: date,
      end_date: date,
      base_key: base
    }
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

  @doc """
  Direction of a `Financial Status`: `:sale`, `:refund` or `:ignore`.

      iex> ReviewRelay.Sales.Google.SalesReport.direction("Charged")
      :sale
      iex> ReviewRelay.Sales.Google.SalesReport.direction("Refund")
      :refund
      iex> ReviewRelay.Sales.Google.SalesReport.direction("Charged back")
      :refund
      iex> ReviewRelay.Sales.Google.SalesReport.direction("Declined")
      :ignore
  """
  @spec direction(String.t() | nil) :: :sale | :refund | :ignore
  def direction(nil), do: :ignore

  def direction(status) do
    text = status |> String.downcase() |> String.replace(~r/[^a-z]+/, " ") |> String.trim()

    cond do
      String.contains?(text, "refund") or String.contains?(text, "chargeback") or text == "charged back" -> :refund
      text in ["charged", "charge"] -> :sale
      true -> :ignore
    end
  end

  @doc """
  Kind of a Google `Product Type` (see the module doc).

      iex> ReviewRelay.Sales.Google.SalesReport.product_kind("inapp")
      "iap"
      iex> ReviewRelay.Sales.Google.SalesReport.product_kind("subs")
      "subscription"
      iex> ReviewRelay.Sales.Google.SalesReport.product_kind("Paid app")
      "download"
      iex> ReviewRelay.Sales.Google.SalesReport.product_kind(nil)
      "other"
  """
  @spec product_kind(String.t() | nil) :: String.t()
  def product_kind(nil), do: "other"

  def product_kind(type) do
    text = type |> String.downcase() |> String.replace(~r/[^a-z]+/, " ") |> String.trim()

    cond do
      String.contains?(text, "sub") -> "subscription"
      Enum.any?(["inapp", "in app", "iap", "managed", "consumable"], &String.contains?(text, &1)) -> "iap"
      text in ["app", "paid app", "paidapp", "application", "game", "apps", "paid application"] -> "download"
      true -> "other"
    end
  end

  # `GPA.1234-5678-9012-34567..0`: the counter after two dots marks a renewal of a subscription.
  defp subscription("subscription", order) do
    if Regex.match?(~r/\.\.\d+\z/, order), do: "renew", else: "new"
  end

  defp subscription(_kind, _order), do: nil

  # Identical rows stay separate rows: the n-th occurrence is part of the key.
  defp number_duplicates(rows) do
    {numbered, _} =
      Enum.map_reduce(rows, %{}, fn row, counts ->
        n = Map.get(counts, row.base_key, 0)

        {row |> Map.delete(:base_key) |> Map.put(:row_key, TSV.key("gplay_sales:n", [row.base_key, n])),
         Map.put(counts, row.base_key, n + 1)}
      end)

    numbered
  end
end
