defmodule MetriOwl.Sales.Apple.FinanceReport do
  @moduledoc """
  Parser of the Finance report `FINANCIAL` (one Apple **fiscal month** and region; pure). These are earnings per
  fiscal month, not bank payments (Apple does not expose payouts).

  Required columns (by header name): `Start Date`, `End Date`, `Vendor Identifier` (the SKU), `Quantity`,
  `Partner Share` (per unit), `Extended Partner Share`, `Partner Share Currency`, `Sales or Return` (`S` or `R`) and
  `Country Of Sale`. Used when present: `Apple Identifier`, `Title`, `Product Type Identifier`, `Customer Price`,
  `Customer Currency`, `Promo Code`, `Pre-order Flag`.

  ## Trailing total rows

  Apple ends the file with summary lines such as `Total_Rows<TAB>12` and `Total_Amount<TAB>...`. Lines whose first
  cell starts with `Total` are **never** data rows. In the consolidated report (region `ZZ`) a summary per country
  follows `Total_Rows`, a second table with its own header line (`Country Of Sale`, `Partner Share Currency`,
  `Quantity`, `Extended Partner Share`): it repeats the amounts of the data rows and is skipped up to the end of the
  file or the next header line of data rows.

  Several sections, each with its own summary lines and possibly its own repeated header line, are accepted as well:
  the `Total_Rows` numbers of all sections are added up. If `Total_Rows` lines are present their sum must
  equal the number of data rows, otherwise the report is rejected (`{:error, {:invalid_report, "total rows ..."}}`: a
  truncated download is not imported). Amount totals are skipped.

  Row maps: `start_date`, `end_date`, `sku`, `apple_identifier`, `title`, `product_type_identifier`,
  `country_of_sale`, `quantity`, `partner_share`, `extended_partner_share`, `partner_share_currency`,
  `sale_or_return`, `customer_price`, `customer_currency` and `row_key` = SHA-256 over `"finance:v1"`, fiscal month,
  region and all of the dimensions above plus promo code and pre-order flag, except quantity and amounts that are
  summed for equal keys (quantity and extended partner share).
  """

  alias MetriOwl.Sales.Apple.TSV

  @required ["start date", "end date", "vendor identifier", "quantity", "partner share", "extended partner share"] ++
              ["partner share currency", "country of sale"]

  # Header line of the summary per country at the end of a consolidated report.
  @country_summary ["country of sale", "partner share currency", "quantity", "extended partner share"]

  @doc "Parses the report of `fiscal_month` (`\"YYYY-MM\"`) and `region`."
  @spec parse(binary(), String.t(), String.t()) ::
          {:ok, %{rows: [map()], raw_rows: non_neg_integer(), declared_rows: non_neg_integer() | nil}}
          | {:error, TSV.invalid()}
  def parse(body, fiscal_month, region) do
    with {:ok, %{headers: headers, rows: rows}} <- TSV.parse(body),
         {data, totals} = split_totals(headers, rows),
         :ok <- TSV.require_columns(headers, @required ++ sale_or_return_column(headers)),
         {:ok, declared} <- declared_rows(headers, totals),
         :ok <- check_declared(declared, length(data)),
         {:ok, parsed} <- TSV.map_rows(data, &row(&1, fiscal_month, region)) do
      merged = TSV.merge_by_key(parsed, & &1.row_key, &add/2)
      {:ok, %{rows: merged, raw_rows: length(parsed), declared_rows: declared}}
    end
  end

  # "Sale or Return" (Finance) and "Sales or Return" (older documentation) are the same column.
  defp sale_or_return_column(headers) do
    if "sales or return" in headers, do: [], else: ["sale or return"]
  end

  # Summary lines go to `totals`. A repeated header line (first cell equals the first header) of a further section is
  # dropped, the summary per country with its header line and all its rows too.
  defp split_totals([first | _] = headers, rows) do
    {data, totals, _part} =
      Enum.reduce(rows, {[], [], :data}, fn row, {data, totals, part} ->
        cond do
          TSV.norm(Map.get(row, first, "")) == first -> {data, totals, :data}
          total_row?(Map.get(row, first)) -> {data, [row | totals], part}
          part == :countries or country_header?(headers, row) -> {data, totals, :countries}
          true -> {[row | data], totals, part}
        end
      end)

    {Enum.reverse(data), Enum.reverse(totals)}
  end

  defp country_header?(headers, row) do
    cells = headers |> Enum.take(length(@country_summary)) |> Enum.map(&TSV.norm(Map.get(row, &1, "")))
    cells == @country_summary
  end

  defp total_row?(cell) when is_binary(cell),
    do: cell |> String.trim() |> String.downcase() |> String.starts_with?("total")

  defp total_row?(_), do: false

  defp declared_rows(headers, totals) do
    [first, second | _] = headers ++ ["", ""]

    totals
    |> Enum.filter(fn row -> row |> Map.get(first, "") |> String.trim() |> String.downcase() == "total_rows" end)
    |> Enum.reduce_while({:ok, nil}, fn row, {:ok, sum} ->
      case Integer.parse(String.trim(Map.get(row, second, ""))) do
        {count, ""} when count >= 0 -> {:cont, {:ok, (sum || 0) + count}}
        _ -> {:halt, {:error, {:invalid_report, "total rows line is not a number"}}}
      end
    end)
  end

  defp check_declared(nil, _count), do: :ok
  defp check_declared(count, count), do: :ok

  defp check_declared(declared, count),
    do: {:error, {:invalid_report, "total rows #{declared} does not match #{count} data rows"}}

  defp row(raw, fiscal_month, region) do
    with {:ok, start_date} <- TSV.date(raw, "start date"),
         {:ok, end_date} <- TSV.date(raw, "end date"),
         {:ok, quantity} <- TSV.int(raw, "quantity"),
         {:ok, share} <- TSV.decimal(raw, "partner share"),
         {:ok, extended} <- TSV.decimal(raw, "extended partner share"),
         {:ok, share_currency} <- TSV.currency(raw, "partner share currency"),
         {:ok, price} <- TSV.decimal(raw, "customer price"),
         {:ok, customer_currency} <- TSV.currency(raw, "customer currency"),
         {:ok, sku} <- required(raw, "vendor identifier"),
         {:ok, sale_or_return} <- sale_or_return(raw) do
      row = %{
        start_date: start_date,
        end_date: end_date,
        sku: sku,
        apple_identifier: TSV.text(raw, "apple identifier"),
        title: TSV.text(raw, "title"),
        product_type_identifier: TSV.text(raw, "product type identifier"),
        country_of_sale: raw |> TSV.text("country of sale") |> upcase(),
        quantity: quantity,
        partner_share: share,
        extended_partner_share: extended,
        partner_share_currency: share_currency,
        sale_or_return: sale_or_return,
        customer_price: price,
        customer_currency: customer_currency
      }

      {:ok, Map.put(row, :row_key, row_key(row, raw, fiscal_month, region))}
    end
  end

  defp sale_or_return(raw) do
    value = TSV.text(raw, "sale or return") || TSV.text(raw, "sales or return")

    case value && value |> String.trim() |> String.upcase() do
      letter when letter in ["S", "R"] -> {:ok, letter}
      _ -> {:error, {:invalid_report, "invalid value in column sale or return"}}
    end
  end

  defp row_key(row, raw, fiscal_month, region) do
    TSV.key("finance:v1", [
      fiscal_month,
      region,
      row.start_date,
      row.end_date,
      row.sku,
      row.apple_identifier,
      row.product_type_identifier,
      row.country_of_sale,
      row.sale_or_return,
      row.partner_share,
      row.partner_share_currency,
      row.customer_price,
      row.customer_currency,
      TSV.text(raw, "promo code"),
      TSV.text(raw, "pre order flag")
    ])
  end

  defp add(first, row) do
    %{
      first
      | quantity: first.quantity + row.quantity,
        extended_partner_share: add_amount(first.extended_partner_share, row.extended_partner_share)
    }
  end

  defp add_amount(nil, other), do: other
  defp add_amount(amount, nil), do: amount
  defp add_amount(a, b), do: Decimal.add(a, b)

  defp required(raw, column) do
    case TSV.text(raw, column) do
      nil -> {:error, {:invalid_report, "empty value in column #{column}"}}
      value -> {:ok, value}
    end
  end

  defp upcase(nil), do: nil
  defp upcase(value), do: String.upcase(value)
end
