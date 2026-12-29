defmodule MetriOwl.Sales.Apple.SubscriptionFinanceReportsTest do
  use ExUnit.Case, async: true

  import MetriOwl.SalesAppleFixtures

  alias MetriOwl.Sales.Apple.{FinanceReport, SubscriptionEventReport, SubscriptionReport}

  @day ~D[2026-11-02]

  describe "SUBSCRIPTION_EVENT" do
    test "parses events by header name" do
      tsv =
        sub_event_tsv([
          sub_event_row(@day),
          sub_event_row(@day, %{
            "Event" => "Cancel",
            "Cancellation Reason" => "Billing",
            "Quantity" => "2",
            "Country" => "us"
          }),
          sub_event_row(@day, %{"Event" => "Subscribe", "Subscription Offer Type" => "Free Trial", "Quantity" => "5"})
        ])

      assert {:ok, %{rows: rows, raw_rows: 3}} = SubscriptionEventReport.parse(tsv, @day)
      assert Enum.map(rows, & &1.event) == ["Renew", "Cancel", "Subscribe"]
      cancel = Enum.find(rows, &(&1.event == "Cancel"))
      assert cancel.cancellation_reason == "Billing" and cancel.country_code == "US" and cancel.quantity == 2
      assert cancel.app_apple_id == apple_id() and cancel.subscription_apple_id == "1500000100"
      assert Enum.find(rows, &(&1.event == "Subscribe")).offer_type == "Free Trial"
      assert rows |> Enum.map(& &1.row_key) |> Enum.uniq() |> length() == 3
    end

    test "identical rows are summed, a missing required column is rejected" do
      assert {:ok, %{rows: [row]}} =
               SubscriptionEventReport.parse(sub_event_tsv([sub_event_row(@day), sub_event_row(@day)]), @day)

      assert row.quantity == 6

      tsv = String.replace(sub_event_tsv([sub_event_row(@day)]), "Quantity", "Qty")
      assert {:error, {:invalid_report, "missing column quantity"}} = SubscriptionEventReport.parse(tsv, @day)

      assert {:error, {:invalid_report, _}} =
               SubscriptionEventReport.parse(sub_event_tsv([sub_event_row(@day, %{"Quantity" => "x"})]), @day)
    end
  end

  describe "SUBSCRIPTION (state)" do
    test "aggregates the rows of an app, subscription and country and sums the offer columns" do
      tsv =
        sub_state_tsv([
          sub_state_row(),
          sub_state_row(%{
            "Standard Subscription Duration" => "1 Year",
            "Active Standard Price Subscriptions" => "5",
            "Subscribers" => "6",
            "Billing Retry" => "2"
          }),
          sub_state_row(%{
            "Country" => "US",
            "Subscribers" => "4",
            "Active Standard Price Subscriptions" => "4",
            "Active Free Trial Introductory Offer Subscriptions" => ""
          })
        ])

      assert {:ok, %{rows: rows, raw_rows: 3}} = SubscriptionReport.parse(tsv, @day)
      de = Enum.find(rows, &(&1.country_code == "DE"))
      assert de.active_standard == 15 and de.active_intro == 4 and de.billing_retry == 3 and de.subscribers == 19
      us = Enum.find(rows, &(&1.country_code == "US"))
      assert us.subscribers == 4 and us.active_intro == 0
    end

    test "requires the subscribers column" do
      tsv = String.replace(sub_state_tsv([sub_state_row()]), "Subscribers", "Total")
      assert {:error, {:invalid_report, "missing column subscribers"}} = SubscriptionReport.parse(tsv, @day)
    end
  end

  describe "FINANCIAL" do
    test "parses lines, skips and validates the trailing total rows" do
      tsv =
        finance_tsv([
          finance_row(),
          finance_row(%{
            "Quantity" => "-1",
            "Extended Partner Share" => "-0.70",
            "Sale or Return" => "R",
            "Country Of Sale" => "AT"
          })
        ])

      assert {:ok, %{rows: rows, raw_rows: 2, declared_rows: 2}} = FinanceReport.parse(tsv, "2026-10", "ZZ")
      sale = Enum.find(rows, &(&1.sale_or_return == "S"))
      assert sale.sku == "com.example.pulse" and sale.quantity == 10
      assert sale.partner_share == Decimal.new("0.70") and sale.extended_partner_share == Decimal.new("7.00")

      assert sale.partner_share_currency == "EUR" and sale.start_date == ~D[2026-10-01] and
               sale.end_date == ~D[2026-10-31]

      assert Enum.find(rows, &(&1.sale_or_return == "R")).quantity == -1
    end

    test "a total rows line that does not match rejects the report (truncated download)" do
      tsv = finance_tsv([finance_row(), finance_row(%{"Country Of Sale" => "AT"})], total_rows: 5)

      assert {:error, {:invalid_report, "total rows 5 does not match 2 data rows"}} =
               FinanceReport.parse(tsv, "2026-10", "ZZ")
    end

    test "a consolidated report with one section per currency adds up the total rows of all sections" do
      eur = finance_tsv([finance_row(), finance_row(%{"Country Of Sale" => "AT"})])

      usd =
        finance_tsv([
          finance_row(%{"Partner Share Currency" => "USD", "Customer Currency" => "USD", "Country Of Sale" => "US"})
        ])

      # Second section with its own (repeated) header line and summary lines, separated by a blank line.
      tsv = eur <> "\n" <> usd

      assert {:ok, %{rows: rows, raw_rows: 3, declared_rows: 3}} = FinanceReport.parse(tsv, "2026-10", "ZZ")
      assert rows |> Enum.map(& &1.partner_share_currency) |> Enum.sort() == ["EUR", "EUR", "USD"]

      # Without the repeated header the sections are added up as well.
      [_header | usd_body] = String.split(usd, "\n")

      assert {:ok, %{raw_rows: 3, declared_rows: 3}} =
               FinanceReport.parse(eur <> Enum.join(usd_body, "\n"), "2026-10", "ZZ")

      # A truncated second section is still rejected.
      truncated = eur <> "\n" <> finance_tsv([finance_row(%{"Country Of Sale" => "US"})], total_rows: 4)

      assert {:error, {:invalid_report, "total rows 6 does not match 3 data rows"}} =
               FinanceReport.parse(truncated, "2026-10", "ZZ")
    end

    test "the summary per country at the end of a consolidated report is no data" do
      de = finance_row()
      us = finance_row(%{"Partner Share Currency" => "USD", "Customer Currency" => "USD", "Country Of Sale" => "US"})
      tsv = consolidated_finance_tsv([de, us])

      # The file of the bug report: 2 data rows, then the header line and 2 rows of the summary ("2 does not match 5").
      assert tsv =~ "Total_Rows\t2\nCountry Of Sale\tPartner Share Currency\tQuantity\tExtended Partner Share\n"
      assert {:ok, %{rows: rows, raw_rows: 2, declared_rows: 2}} = FinanceReport.parse(tsv, "2026-10", "ZZ")
      assert rows |> Enum.map(& &1.country_of_sale) |> Enum.sort() == ["DE", "US"]
      assert Enum.all?(rows, &(&1.quantity == 10 and &1.extended_partner_share == Decimal.new("7.00")))

      # A further section with its own header line is read again, with or without a blank line before.
      assert {:ok, %{raw_rows: 3, declared_rows: 3}} =
               FinanceReport.parse(tsv <> consolidated_finance_tsv([de]), "2026-10", "ZZ")

      # A truncated download is still rejected.
      assert {:error, {:invalid_report, "total rows 3 does not match 2 data rows"}} =
               FinanceReport.parse(consolidated_finance_tsv([de, us], total_rows: 3), "2026-10", "ZZ")
    end

    test "works without total lines and sums identical lines" do
      tsv = finance_tsv([finance_row(), finance_row()], total_rows: :none)
      assert {:ok, %{rows: [row], declared_rows: nil}} = FinanceReport.parse(tsv, "2026-10", "ZZ")
      assert row.quantity == 20 and row.extended_partner_share == Decimal.new("14.00")
    end

    test "rejects an unknown sale or return flag and missing columns" do
      assert {:error, {:invalid_report, "invalid value in column sale or return (line 2)"}} =
               FinanceReport.parse(finance_tsv([finance_row(%{"Sale or Return" => "X"})]), "2026-10", "ZZ")

      tsv = String.replace(finance_tsv([finance_row()]), "Partner Share Currency", "Currency")

      assert {:error, {:invalid_report, "missing column partner share currency"}} =
               FinanceReport.parse(tsv, "2026-10", "ZZ")
    end

    test "row keys depend on fiscal month and region" do
      tsv = finance_tsv([finance_row()])
      assert {:ok, %{rows: [a]}} = FinanceReport.parse(tsv, "2026-10", "ZZ")
      assert {:ok, %{rows: [b]}} = FinanceReport.parse(tsv, "2026-10", "EU")
      assert {:ok, %{rows: [c]}} = FinanceReport.parse(tsv, "2026-10", "ZZ")
      assert a.row_key != b.row_key and a.row_key == c.row_key
    end
  end
end
