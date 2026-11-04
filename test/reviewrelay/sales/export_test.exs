defmodule ReviewRelay.Sales.ExportTest do
  use ReviewRelay.DataCase

  import ReviewRelay.SalesIntelFixtures

  alias ReviewRelay.Sales.Export
  alias ReviewRelay.{SalesFixtures, TestTenants, UserError}

  @opts [today: ~D[2026-11-04]]
  @from ~D[2026-10-30]
  @to ~D[2026-10-31]

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant, %{name: "Alpha, \"Pro\""})
    source = source!(tenant)
    admin = SalesFixtures.actor_for(tenant, "admin")
    viewer = SalesFixtures.actor_for(tenant, "viewer", apps: [app])

    download_series(tenant, source, app, @from, @to, 10)

    insert_daily(tenant, source, app, [
      %{
        report_date: @from,
        kind: "iap",
        units: 2,
        transactions: 2,
        proceeds_currency: "EUR",
        proceeds: Decimal.new("1.40"),
        customer_total: Decimal.new("1.98")
      },
      %{
        report_date: @from,
        kind: "iap",
        units: 1,
        transactions: 1,
        proceeds_currency: "USD",
        country_code: "US",
        proceeds: Decimal.new("-0.5"),
        customer_total: Decimal.new("0.99"),
        refund_units: 1
      }
    ])

    %{tenant: tenant, app: app, source: source, admin: admin, viewer: viewer}
  end

  defp export(actor, kind, extra \\ %{}, opts \\ @opts) do
    filters = filters(Map.merge(%{from: @from, to: @to}, extra))
    {:ok, stream, filename} = Export.csv_stream(actor, kind, filters, opts)
    lines = stream |> Enum.to_list() |> IO.iodata_to_binary() |> String.split("\r\n", trim: true)
    {lines, filename}
  end

  describe "daily" do
    test "financial actors get money per currency, long format, counts only in the first row", %{admin: admin} do
      {[header | rows], filename} = export(admin, :daily)

      assert filename == "sales-daily-2026-10-30_2026-10-31.csv"

      assert header ==
               "date,period_end,store,downloads,first_downloads,redownloads,updates,impressions,page_views,installs,uninstalls,device_installs,device_uninstalls,device_updates,units_sold,refund_units,transactions,currency,proceeds,revenue,refund_proceeds"

      # Oct 30: EUR row (with counts), USD row (counts empty); Oct 31: one row without money. The Google install
      # columns stay empty for Apple data (no data is not zero).
      assert rows == [
               "2026-10-30,2026-10-30,all,10,10,0,0,,,,,,,,3,1,3,EUR,1.40,1.98,",
               String.duplicate(",", 17) <> "USD,-0.50,0.99,",
               "2026-10-31,2026-10-31,all,10,10,0,0,,,,,,,,0,0,0,,,,"
             ]
    end

    test "non-financial actors get no money columns at all", %{viewer: viewer} do
      {[header | rows], _} = export(viewer, :daily)
      refute header =~ "proceeds"
      refute header =~ "currency"
      refute header =~ "revenue"

      assert rows == [
               "2026-10-30,2026-10-30,all,10,10,0,0,,,,,,,,3,1,3",
               "2026-10-31,2026-10-31,all,10,10,0,0,,,,,,,,0,0,0"
             ]
    end

    test "no data is an empty cell, never zero", %{tenant: tenant} do
      empty = SalesFixtures.actor_for(tenant, "admin")
      other = app_fixture(tenant)
      {[_header | rows], _} = export(empty, :daily, %{app_ids: [other.id]})

      assert rows == [
               "2026-10-30,2026-10-30,all" <> String.duplicate(",", 18),
               "2026-10-31,2026-10-31,all" <> String.duplicate(",", 18)
             ]
    end

    test "the BOM is optional and part of the first line", %{admin: admin} do
      {:ok, stream, _} =
        Export.csv_stream(admin, :daily, filters(%{from: @from, to: @to}), Keyword.put(@opts, :bom, true))

      assert stream |> Enum.to_list() |> IO.iodata_to_binary() |> String.starts_with?(Export.bom() <> "date,")

      {:ok, plain, _} = Export.csv_stream(admin, :daily, filters(%{from: @from, to: @to}), @opts)
      refute plain |> Enum.to_list() |> IO.iodata_to_binary() |> String.starts_with?(Export.bom())
    end
  end

  describe "breakdowns" do
    test "countries: one row per country, shares as plain decimals", %{admin: admin} do
      {[header, de, us], _} = export(admin, :countries)
      assert String.starts_with?(header, "country,stores,downloads,")
      assert String.starts_with?(de, "DE,apple,20,20,0,0,,,,,,,,2,0,2,1,EUR,1.40,1.98,")
      assert String.starts_with?(us, "US,apple,0,0,0,0,,,,,,,,1,1,1,0,USD,-0.50,0.99,")
    end

    test "platforms", %{viewer: viewer} do
      {[header, ios], _} = export(viewer, :platforms)
      assert header =~ "platform,store,downloads"
      assert String.starts_with?(ios, "ios,apple,20,")
    end

    test "product titles are protected against formula injection", %{
      tenant: tenant,
      app: app,
      source: source,
      admin: admin
    } do
      SalesFixtures.fact_fixture(tenant, source, app, %{
        report_date: @from,
        sku: "EVIL",
        title: "=HYPERLINK(\"http://evil.example\",\"x\")",
        product_kind: "iap",
        units: 1,
        proceeds_total: Decimal.new("1.00"),
        customer_total: Decimal.new("1.00"),
        proceeds_currency: "EUR"
      })

      {[_header | rows], _} = export(admin, :products)
      assert Enum.any?(rows, &String.contains?(&1, "'=HYPERLINK(\"\"http://evil.example\"\",\"\"x\"\")"))
      refute Enum.any?(rows, &String.contains?(&1, ",=HYPERLINK"))
      refute Enum.any?(rows, &String.contains?(&1, ",\"=HYPERLINK"))
    end

    test "cells with commas and quotes follow RFC 4180", %{admin: admin, tenant: tenant, app: app, source: source} do
      SalesFixtures.fact_fixture(tenant, source, app, %{
        report_date: @from,
        sku: "S1",
        title: "A, B",
        product_kind: "iap",
        units: 1
      })

      {[_header | rows], _} = export(admin, :products)
      assert Enum.any?(rows, &String.contains?(&1, "\"A, B\""))
      {[_ | detail], _} = export(admin, :daily_detail)
      assert Enum.any?(detail, &String.contains?(&1, "\"Alpha, \"\"Pro\"\"\""))
    end
  end

  describe "funnel, combined, payouts, insights, detail" do
    test "funnel", %{tenant: tenant, app: app, source: source, admin: admin} do
      insert_engagement(tenant, source, app, [
        {@from, "impression", 1000},
        {@from, "page_view", 250},
        {@from, "first_time_download", 50}
      ])

      {[header | rows], _} = export(admin, :funnel)
      assert header == "date,period_end,impressions,page_views,first_downloads,redownloads,view_rate,download_rate"
      assert hd(rows) == "2026-10-30,2026-10-30,1000,250,50,,0.25,0.2"
    end

    test "combined has reviews and releases, money only for financial actors", %{
      tenant: tenant,
      app: app,
      admin: admin,
      viewer: viewer
    } do
      review!(tenant, app, @from, 2)
      release!(tenant, app, "2.0", @from)

      {[header, first | _], _} = export(admin, :combined)
      assert header =~ "currency,proceeds,revenue"
      # downloads (Apple), installs (Google, empty here), units sold, then the reviews
      assert String.starts_with?(first, "2026-10-30,2026-10-30,10,,3,1,2,1,")
      assert first =~ "2.0"

      {[viewer_header | _], _} = export(viewer, :combined)
      refute viewer_header =~ "proceeds"
    end

    test "payouts need a financial actor", %{tenant: tenant, app: app, source: source, admin: admin, viewer: viewer} do
      assert {:error, %UserError{}} = Export.csv_stream(viewer, :payouts, filters(), @opts)

      SalesFixtures.finance_line_fixture(tenant, source, app, %{
        fiscal_month: "2026-10",
        region_code: "ZZ",
        quantity: 3,
        extended_partner_share: Decimal.new("2.10")
      })

      {[header, row | _], _} = export(admin, :payouts)
      assert header == "store,fiscal_month,currency,transaction_type,lines,earnings,returns,quantity,regions"
      assert row == "apple,2026-10,EUR,,,2.10,,3,ZZ"
    end

    test "insights: financial insights are not exported to non-financial actors", %{
      tenant: tenant,
      app: app,
      admin: admin,
      viewer: viewer
    } do
      SalesFixtures.insight_fixture(tenant, app, %{
        kind: "downloads_drop",
        period_start: ~D[2026-10-25],
        period_end: ~D[2026-10-31]
      })

      SalesFixtures.insight_fixture(tenant, app, %{
        kind: "sales_drop",
        metric: "proceeds",
        financial: true,
        currency: "EUR",
        period_start: ~D[2026-10-25],
        period_end: ~D[2026-10-31]
      })

      {admin_lines, _} = export(admin, :insights)
      {viewer_lines, _} = export(viewer, :insights)
      assert length(admin_lines) == 3
      assert length(viewer_lines) == 2
      refute Enum.any?(viewer_lines, &String.contains?(&1, "proceeds"))
    end

    test "daily_detail is a lazy stream of raw rows", %{admin: admin, viewer: viewer} do
      {:ok, stream, _} = Export.csv_stream(admin, :daily_detail, filters(%{from: @from, to: @to}), @opts)
      refute is_list(stream)

      {[header | rows], _} = export(admin, :daily_detail)

      assert header ==
               "date,app_id,app,country,platform,store,kind,units,gross_units,refund_units,transactions,currency,proceeds,revenue,refund_proceeds"

      assert length(rows) == 4

      {[viewer_header | _], _} = export(viewer, :daily_detail)
      refute viewer_header =~ "proceeds"
    end

    test "unknown kinds are refused", %{admin: admin} do
      assert {:error, %UserError{}} = Export.csv_stream(admin, "nope", filters(), @opts)
      assert {:ok, _, "sales-daily-" <> _} = Export.csv_stream(admin, "daily", filters(), @opts)
    end
  end

  describe "isolation" do
    test "a restricted viewer never exports other apps and another tenant exports nothing", %{
      tenant: tenant,
      viewer: viewer,
      source: source
    } do
      other = app_fixture(tenant, %{name: "Hidden"})
      download_series(tenant, source, other, @from, @to, 999)

      {rows, _} = export(viewer, :countries)
      refute Enum.any?(rows, &String.contains?(&1, "999"))
      {products, _} = export(viewer, :products)
      refute Enum.any?(products, &String.contains?(&1, "Hidden"))

      b_admin = SalesFixtures.actor_for(TestTenants.b(), "admin")
      {[_header | b_rows], _} = export(b_admin, :countries)
      assert b_rows == []
    end
  end
end
