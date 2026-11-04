defmodule ReviewRelay.Sales.Apple.SalesReportTest do
  use ExUnit.Case, async: true

  import ReviewRelay.SalesAppleFixtures

  alias ReviewRelay.Sales.Apple.SalesReport

  @day ~D[2026-11-02]

  defp parse!(tsv, day \\ @day) do
    assert {:ok, result} = SalesReport.parse(tsv, day)
    result
  end

  test "parses every product type of a varied day with per-unit money and totals" do
    %{rows: rows, raw_rows: 10} = @day |> sales_day_rows() |> sales_tsv() |> parse!()
    assert length(rows) == 10

    paid = Enum.find(rows, &(&1.product_type_identifier == "1" and &1.units == 2))
    assert paid.developer_proceeds == Decimal.new("0.70")
    assert paid.proceeds_total == Decimal.new("1.40")
    assert paid.customer_total == Decimal.new("1.98")
    assert paid.proceeds_currency == "EUR" and paid.customer_currency == "EUR"
    assert paid.begin_date == @day and paid.end_date == @day
    assert paid.country_code == "DE"
    assert paid.apple_identifier == apple_id()

    free = Enum.find(rows, &(&1.product_type_identifier == "1F"))
    assert free.units == 40 and free.proceeds_total == Decimal.new(0)
    assert free.proceeds_currency == nil

    refund = Enum.find(rows, &(&1.units == -1))
    assert refund.proceeds_total == Decimal.new("-0.70")
    assert refund.customer_total == Decimal.new("-0.99")
  end

  test "keeps currencies apart and never converts" do
    %{rows: rows} = @day |> sales_day_rows() |> sales_tsv() |> parse!()
    currencies = rows |> Enum.map(& &1.proceeds_currency) |> Enum.uniq() |> Enum.sort()
    assert currencies == [nil, "EUR", "JPY", "USD"]
    jpy = Enum.find(rows, &(&1.proceeds_currency == "JPY"))
    assert jpy.developer_proceeds == Decimal.new("70") and jpy.proceeds_total == Decimal.new("280")
  end

  test "in-app purchases carry their parent identifier, subscriptions their kind" do
    %{rows: rows} = @day |> sales_day_rows() |> sales_tsv() |> parse!()
    iap = Enum.find(rows, &(&1.product_type_identifier == "IA1"))
    assert iap.parent_identifier == "com.example.pulse" and iap.sku == "pulse.pro"
    assert Enum.find(rows, &(&1.subscription == "new")).units == 1
    assert Enum.find(rows, &(&1.subscription == "renew")).units == 6
  end

  test "column order, extra columns, CRLF line ends and a BOM do not matter" do
    rows = sales_day_rows(@day)
    plain = parse!(sales_tsv(rows))

    shuffled_headers = sales_headers() |> Enum.reverse()

    other =
      rows
      |> sales_tsv(headers: shuffled_headers, extra: %{"Brand New Apple Column" => "x"}, eol: "\r\n")
      |> then(&("﻿" <> &1))
      |> parse!()

    assert Enum.map(plain.rows, & &1.row_key) == Enum.map(other.rows, & &1.row_key)
    assert plain.rows == other.rows
  end

  test "row keys are stable, unique per natural dimension and depend on the report day" do
    %{rows: rows} = @day |> sales_day_rows() |> sales_tsv() |> parse!()
    keys = Enum.map(rows, & &1.row_key)
    assert length(Enum.uniq(keys)) == length(keys)
    assert Enum.all?(keys, &Regex.match?(~r/\A[0-9a-f]{64}\z/, &1))

    %{rows: next} = @day |> sales_day_rows() |> sales_tsv() |> parse!(~D[2026-11-03])
    assert MapSet.disjoint?(MapSet.new(keys), MapSet.new(Enum.map(next, & &1.row_key)))
  end

  test "a sale and a refund with identical dimensions stay two rows" do
    %{rows: rows} = [sales_row(@day, %{"Units" => "3"}), sales_row(@day, %{"Units" => "-2"})] |> sales_tsv() |> parse!()
    assert Enum.map(rows, & &1.units) == [3, -2]
  end

  test "0.70 and 0.7 produce the same key and identical rows are summed" do
    rows = [
      sales_row(@day, %{"Developer Proceeds" => "0.70"}),
      sales_row(@day, %{"Developer Proceeds" => "0.7", "Units" => "3"})
    ]

    %{rows: [row], raw_rows: 2} = rows |> sales_tsv() |> parse!()
    assert row.units == 5 and row.proceeds_total == Decimal.new("3.50")
  end

  test "a missing required column rejects the whole report" do
    headers = List.delete(sales_headers(), "Units")

    assert {:error, {:invalid_report, "missing column units"}} =
             SalesReport.parse(sales_tsv([sales_row(@day)], headers: headers), @day)

    assert {:error, {:invalid_report, _}} = SalesReport.parse("<html>Service unavailable</html>", @day)
    assert {:error, {:invalid_report, "the report is empty"}} = SalesReport.parse("", @day)
  end

  test "invalid numbers, dates and currencies name the line and reject everything" do
    good = sales_row(@day)

    assert {:error, {:invalid_report, "invalid number in column units (line 3)"}} =
             SalesReport.parse(sales_tsv([good, sales_row(@day, %{"Units" => "abc"})]), @day)

    assert {:error, {:invalid_report, "invalid decimal in column developer proceeds (line 2)"}} =
             SalesReport.parse(sales_tsv([sales_row(@day, %{"Developer Proceeds" => "0,70"})]), @day)

    assert {:error, {:invalid_report, "invalid date in column begin date (line 2)"}} =
             SalesReport.parse(sales_tsv([sales_row(@day, %{"Begin Date" => "31/31/2026"})]), @day)

    assert {:error, {:invalid_report, "invalid currency code in column customer currency (line 2)"}} =
             SalesReport.parse(sales_tsv([sales_row(@day, %{"Customer Currency" => "EURO"})]), @day)
  end

  test "a row with more filled cells than headers is malformed, trailing empty cells are fine" do
    tsv = sales_tsv([sales_row(@day)])
    assert {:ok, _} = SalesReport.parse(String.replace(tsv, ~r/\n\z/, "\t\t\n"), @day)

    assert {:error, {:invalid_report, "malformed row (line 2)"}} =
             SalesReport.parse(String.replace(tsv, ~r/\n\z/, "\tsurplus\n"), @day)
  end

  test "a header-only report is a valid empty day" do
    assert %{rows: [], raw_rows: 0} = parse!(sales_tsv([]))
  end
end
