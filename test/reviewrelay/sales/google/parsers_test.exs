defmodule ReviewRelay.Sales.Google.ParsersTest do
  use ExUnit.Case, async: true

  import ReviewRelay.SalesGoogleFixtures

  alias ReviewRelay.Sales.Google.{Archive, CSV, EarningsReport, InstallsReport, SalesReport}

  @day ~D[2026-10-15]

  describe "CSV reading" do
    test "UTF-8, UTF-8 with BOM, UTF-16LE and UTF-16BE give the same rows" do
      text = "Date,Package Name\n2026-10-15,com.example.a\n"

      for body <- [text, <<0xEF, 0xBB, 0xBF>> <> text, utf16le(text), utf16be(text)] do
        assert {:ok, %{headers: ["date", "package name"], rows: rows}} = CSV.parse(body)
        assert [%{"date" => "2026-10-15", "package name" => "com.example.a"}] = Enum.to_list(rows)
      end
    end

    test "UTF-16 without a byte order mark is recognised" do
      text = "Date,Package Name\n2026-10-15,x\n"
      assert {:ok, %{rows: rows}} = CSV.parse(:unicode.characters_to_binary(text, :utf8, {:utf16, :little}))
      assert [%{"package name" => "x"}] = Enum.to_list(rows)
    end

    test "quoted fields keep commas, quotes and line breaks; CRLF and CR line ends work" do
      body = "A,B,C\r\n\"x, y\",\"he said \"\"hi\"\"\",\"line1\nline2\"\r\n1,2,3\r4,5,6"
      assert {:ok, %{rows: rows, count: 3}} = CSV.parse(body)

      assert [
               %{"a" => "x, y", "b" => ~s(he said "hi"), "c" => "line1\nline2"},
               %{"a" => "1", "b" => "2", "c" => "3"},
               %{"a" => "4", "b" => "5", "c" => "6"}
             ] = Enum.to_list(rows)
    end

    test "a trailing delimiter is an empty last cell; blank lines are skipped; short rows are padded" do
      assert {:ok, %{rows: rows}} = CSV.parse("A,B,C\n1,2,\n\n3\n")
      assert [%{"c" => ""}, %{"a" => "3", "b" => "", "c" => ""}] = Enum.to_list(rows)
    end

    test "semicolon and tab delimited files are detected from the header" do
      assert {:ok, %{rows: rows}} = CSV.parse("A;B\n1;2\n")
      assert [%{"a" => "1", "b" => "2"}] = Enum.to_list(rows)
      assert {:ok, %{rows: rows}} = CSV.parse("A\tB\n1\t2\n")
      assert [%{"b" => "2"}] = Enum.to_list(rows)
    end

    test "NUL bytes are removed, invalid text and structural problems are refused" do
      assert {:ok, %{rows: rows}} = CSV.parse("A,B\n1,a" <> <<0>> <> "b\n")
      assert [%{"b" => "ab"}] = Enum.to_list(rows)

      assert {:error, {:invalid_report, "the report is not valid UTF-8 text"}} =
               CSV.parse(<<"A,B\n1,", 0xC3, 0x28, "\n">>)

      assert {:error, {:invalid_report, "unterminated quote"}} = CSV.parse("A,B\n1,\"open\n")
      assert {:error, {:invalid_report, "unexpected character after a quoted field"}} = CSV.parse("A,B\n\"x\"y,2\n")
      assert {:error, {:invalid_report, "malformed row (record 2)"}} = CSV.parse("A,B\n1,2,3\n")
      assert {:error, {:invalid_report, "the report is empty"}} = CSV.parse("")
      # a month without orders is a header-only file: valid, zero rows
      assert {:ok, %{count: 0, rows: rows}} = CSV.parse("A,B\n")
      assert Enum.to_list(rows) == []
      assert {:error, {:invalid_report, "the report has too many rows"}} = CSV.parse("A\n1\n2\n3\n", max_rows: 2)
    end

    test "amounts accept thousands separators but never guess a decimal comma; absurd numbers are refused" do
      assert {:ok, d} = CSV.money(%{"a" => "1,234.56"}, "a")
      assert Decimal.equal?(d, Decimal.new("1234.56"))
      assert {:ok, nil} = CSV.money(%{"a" => ""}, "a")
      assert {:error, {:invalid_report, "invalid amount in column a"}} = CSV.money(%{"a" => "12,5"}, "a")
      assert {:error, {:invalid_report, _}} = CSV.money(%{"a" => "1e400"}, "a")
      assert {:error, {:invalid_report, _}} = CSV.money(%{"a" => "999999999999"}, "a")
      assert {:error, {:invalid_report, _}} = CSV.money(%{"a" => "NaN"}, "a")
    end

    test "dates: ISO, US numeric and month name formats" do
      assert {:ok, ~D[2026-10-05]} = CSV.date(%{"d" => "2026-10-05"}, "d")
      assert {:ok, ~D[2026-10-05]} = CSV.date(%{"d" => "10/05/2026"}, "d")
      assert {:ok, ~D[2026-10-05]} = CSV.date(%{"d" => "Oct 5, 2026"}, "d")
      assert {:error, {:invalid_report, _}} = CSV.date(%{"d" => "5th of October"}, "d")
      assert {:error, {:invalid_report, _}} = CSV.date(%{"d" => "2026-02-30"}, "d")
    end
  end

  describe "ZIP archives" do
    test "plain data and archives are unpacked in memory" do
      assert {:ok, [%{name: "", data: "A\n1\n"}]} = Archive.csv_entries("A\n1\n")
      assert {:ok, [%{name: "r.csv", data: "A\n1\n"}]} = Archive.csv_entries(zip("r.csv", "A\n1\n"))
    end

    test "non-CSV entries are ignored, an archive without CSV is invalid" do
      assert {:ok, [%{name: "a.csv"}]} = Archive.csv_entries(zip([{"readme.txt", "x"}, {"a.csv", "A\n1\n"}]))
      assert {:error, :invalid_response} = Archive.csv_entries(zip("readme.txt", "x"))
      assert {:error, :invalid_response} = Archive.csv_entries("PK" <> <<3, 4>> <> "garbage")
    end

    test "entry count and size caps refuse the archive before it is inflated" do
      many = zip(for i <- 1..5, do: {"f#{i}.csv", "A\n1\n"})
      assert {:error, :too_large} = Archive.csv_entries(many, max_entries: 3)

      big = zip("big.csv", String.duplicate("0", 2_000_000))
      assert byte_size(big) < 20_000
      assert {:error, :too_large} = Archive.csv_entries(big, max_entry_bytes: 1_000_000)
      assert {:error, :too_large} = Archive.csv_entries(big, max_total_bytes: 1_000_000)
      assert {:error, :too_large} = Archive.csv_entries(String.duplicate("a", 1_001), max_total_bytes: 1_000)
    end
  end

  describe "sales report" do
    test "parses charges, refunds, kinds, currencies and skips unknown statuses" do
      assert {:ok, %{rows: rows, raw_rows: 7, skipped: 1}} = SalesReport.parse(sales_csv(sales_day_rows(@day)))
      assert length(rows) == 6

      [app, refund, iap, sub_new, sub_renew, yen] = rows

      assert %{product_kind: "download", units: 1, customer_currency: "EUR", country_code: "DE", platform: "android"} =
               app

      assert Decimal.equal?(app.customer_price, Decimal.new("1.00")) and
               Decimal.equal?(app.customer_total, Decimal.new("1.00"))

      assert app.report_date == @day and app.parent_identifier == package() and app.sku == package()

      # No developer proceeds exist in the Google sales report: unknown, never zero.
      for row <- rows do
        assert is_nil(row.developer_proceeds) and is_nil(row.proceeds_total) and is_nil(row.proceeds_currency)
      end

      assert %{units: -1} = refund
      assert Decimal.equal?(refund.customer_total, Decimal.new("-1.00"))
      assert Decimal.equal?(refund.customer_price, Decimal.new("1.00"))

      assert %{product_kind: "iap", title: ~s(Pro "unlock", lifetime), customer_currency: "USD", country_code: "US"} =
               iap

      assert iap.sku == "pulse.pro" and iap.parent_identifier == package() and is_nil(iap.subscription)

      assert %{product_kind: "subscription", subscription: "new"} = sub_new
      assert %{product_kind: "subscription", subscription: "renew"} = sub_renew

      assert %{customer_currency: "JPY"} = yen
      assert Decimal.equal?(yen.customer_total, Decimal.new("1100"))
      assert length(Enum.uniq_by(rows, & &1.row_key)) == 6
    end

    test "column order, extra columns, localized-free aliases and encoding do not matter" do
      row = sales_row(@day, %{"Extra" => "x"})
      headers = Enum.reverse(sales_headers()) |> Enum.map(&if(&1 == "Currency of Sale", do: "Sale Currency", else: &1))
      row = Map.put(row, "Sale Currency", row["Currency of Sale"])
      body = csv(headers ++ ["Extra"], [row])

      assert {:ok, %{rows: [parsed]}} = SalesReport.parse(body)
      assert parsed.customer_currency == "EUR"
      assert {:ok, %{rows: [^parsed]}} = SalesReport.parse(utf16le(body))
    end

    test "identical rows stay separate rows with distinct deterministic keys" do
      row = sales_row(@day, %{"Order Number" => "GPA.1", "Order Charged Timestamp" => "1"})
      assert {:ok, %{rows: [a, b]}} = SalesReport.parse(sales_csv([row, row]))
      assert a.row_key != b.row_key
      assert {:ok, %{rows: [^a, ^b]}} = SalesReport.parse(sales_csv([row, row]))
    end

    test "a missing required column or a bad value refuses the whole report" do
      body = sales_csv([sales_row(@day)], headers: List.delete(sales_headers(), "Charged Amount"))
      assert {:error, {:invalid_report, "missing column charged amount"}} = SalesReport.parse(body)

      body = sales_csv([sales_row(@day)], headers: List.delete(sales_headers(), "Currency of Sale"))
      assert {:error, {:invalid_report, "missing column currency of sale"}} = SalesReport.parse(body)

      good = sales_row(@day)

      for {column, value} <- [
            {"Charged Amount", "abc"},
            {"Charged Amount", ""},
            {"Order Charged Date", "31.10.2026"},
            {"Currency of Sale", "EURO"},
            {"Charged Amount", "99999999999999"},
            {"Product ID", ""}
          ] do
        assert {:error, {:invalid_report, _}} = SalesReport.parse(sales_csv([good, Map.put(good, column, value)]))
      end
    end

    test "buyer personal data columns are never part of a row" do
      assert {:ok, %{rows: [row]}} = SalesReport.parse(sales_csv([sales_row(@day)]))
      refute inspect(row) =~ "Berlin"
      refute inspect(row) =~ "10115"
    end

    test "status and product type classification" do
      assert SalesReport.direction("Charged") == :sale
      assert SalesReport.direction("Refund") == :refund
      assert SalesReport.direction("Chargeback") == :refund
      assert SalesReport.direction("Pending") == :ignore
      assert SalesReport.product_kind("Paid app") == "download"
      assert SalesReport.product_kind("inapp") == "iap"
      assert SalesReport.product_kind("subs") == "subscription"
      assert SalesReport.product_kind("weird") == "other"
    end
  end

  describe "earnings report" do
    test "fees, taxes and refunds are separate lines with their sign and merchant currency" do
      assert {:ok, %{rows: rows, raw_rows: 5}} = EarningsReport.parse(earnings_csv(earnings_month_rows(@day)))
      assert Enum.map(rows, & &1.transaction_type) == ["Charge", "Google fee", "Tax", "Charge refund", "Charge"]
      assert Enum.map(rows, & &1.quantity) == [1, 0, 0, -1, 1]
      assert Enum.map(rows, & &1.sale_or_return) == ["S", "S", "S", "R", "S"]

      [charge, fee, _tax, refund, usd] = rows
      assert charge.fiscal_month == "2026-10" and charge.start_date == @day and charge.apple_identifier == package()
      assert Decimal.equal?(fee.extended_partner_share, Decimal.new("-0.15"))
      assert Decimal.equal?(refund.extended_partner_share, Decimal.new("-1.00"))
      assert usd.partner_share_currency == "EUR" and usd.customer_currency == "USD"
      assert Decimal.equal?(usd.customer_price, Decimal.new("2.99"))
      assert Decimal.equal?(usd.extended_partner_share, Decimal.new("2.75"))
      assert is_nil(charge.partner_share)
      assert length(Enum.uniq_by(rows, & &1.row_key)) == 5
    end

    test "date formats of the transaction date and missing required columns" do
      for date <- ["Oct 5, 2026", "2026-10-05", "10/05/2026"] do
        assert {:ok, %{rows: [%{start_date: ~D[2026-10-05]}]}} =
                 EarningsReport.parse(earnings_csv([earnings_row(~D[2026-10-05], %{"Transaction Date" => date})]))
      end

      body = earnings_csv([earnings_row(@day)], headers: List.delete(earnings_headers(), "Merchant Currency"))
      assert {:error, {:invalid_report, "missing column merchant currency"}} = EarningsReport.parse(body)

      assert {:error, {:invalid_report, _}} =
               EarningsReport.parse(earnings_csv([earnings_row(@day, %{"Amount (Merchant Currency)" => "x"})]))
    end
  end

  describe "installs report" do
    test "overview rows become measures; blank cells produce no row; zero is a real value" do
      rows = [installs_overview_row(@day, %{"Daily User Uninstalls" => "", "Daily Device Upgrades" => "0"})]
      assert {:ok, %{rows: parsed}} = InstallsReport.parse(utf16le(installs_overview_csv(rows)), "overview")

      by = Map.new(parsed, &{&1.measure, &1.count})

      assert by == %{
               "install_user" => 10,
               "install_device" => 12,
               "uninstall_device" => 4,
               "update_device" => 0,
               "active_device" => 800
             }

      assert Enum.all?(parsed, &(&1.source_type == "overview" and is_nil(&1.territory) and &1.package == package()))
    end

    test "country rows carry the territory and no active-device snapshot" do
      rows = [installs_country_row(@day, "DE"), installs_country_row(@day, "us"), installs_country_row(@day, "Unknown")]
      assert {:ok, %{rows: parsed}} = InstallsReport.parse(utf16le(installs_country_csv(rows)), "country")
      assert parsed |> Enum.map(& &1.territory) |> Enum.uniq() |> Enum.sort() == [nil, "DE", "US"]
      refute Enum.any?(parsed, &(&1.measure == "active_device"))
      assert length(Enum.uniq_by(parsed, & &1.row_key)) == length(parsed)
    end

    test "duplicate days are summed for flows, the snapshot keeps the first value" do
      rows = [installs_overview_row(@day), installs_overview_row(@day, %{"Active Device Installs" => "900"})]
      assert {:ok, %{rows: parsed}} = InstallsReport.parse(installs_overview_csv(rows), "overview")
      by = Map.new(parsed, &{&1.measure, &1.count})
      assert by["install_user"] == 20 and by["active_device"] == 800
    end

    test "missing columns, no metric columns, negative and non-numeric counts are refused" do
      assert {:error, {:invalid_report, "missing column country"}} =
               InstallsReport.parse(installs_overview_csv([installs_overview_row(@day)]), "country")

      body = csv(["Date", "Package Name"], [%{"Date" => "2026-10-01", "Package Name" => "x"}])
      assert {:error, {:invalid_report, "no known install columns"}} = InstallsReport.parse(body, "overview")

      for value <- ["-3", "abc", "9999999999999"] do
        body = installs_overview_csv([installs_overview_row(@day, %{"Daily User Installs" => value})])
        assert {:error, {:invalid_report, _}} = InstallsReport.parse(body, "overview")
      end
    end
  end
end
