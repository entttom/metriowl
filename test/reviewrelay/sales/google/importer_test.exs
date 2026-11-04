defmodule ReviewRelay.Sales.Google.ImporterTest do
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.SalesGoogleFixtures

  alias ReviewRelay.Sales.{
    Importer,
    SalesDaily,
    SalesEngagement,
    SalesFact,
    SalesFinanceLine,
    SalesImport,
    SalesProduct
  }

  @month ~D[2026-10-01]
  @day ~D[2026-10-15]

  setup do
    tenant = TestTenants.a()
    Map.put(setup_source(tenant), :tenant, tenant)
  end

  defp rows(tenant, resource), do: Ash.read!(resource, ReviewRelay.Tenancy.system_opts(tenant.id))

  defp info(kind, name, token, extra \\ %{}),
    do: Map.merge(%{kind: kind, month: @month, name: name, token: token, bytes: 100}, extra)

  defp import_sales(tenant, source, rows, token \\ "t1") do
    Importer.import_google(tenant.id, source, info("google_sales", "salesreport_202610.zip", token), [sales_csv(rows)])
  end

  defp daily(tenant), do: tenant |> rows(SalesDaily) |> Enum.sort_by(&{&1.report_date, &1.kind, &1.customer_currency})

  describe "sales: facts, products and the daily aggregation" do
    test "money semantics: customer billing per buyer currency, proceeds unknown (nil), refunds negative",
         %{tenant: tenant, source: source, app: app} do
      assert {:ok, %{outcome: :imported, rows: 6, import: imp}} = import_sales(tenant, source, sales_day_rows(@day))
      assert imp.kind == "google_sales" and imp.frequency == "MONTHLY" and imp.status == "complete"
      assert imp.period_start == @month and imp.period_end == ~D[2026-10-31]
      assert imp.discriminator == "salesreport_202610.zip" and imp.checksum == "t1" and imp.revision == 1

      facts = rows(tenant, SalesFact)
      assert length(facts) == 6
      assert Enum.all?(facts, &(&1.platform == "android" and &1.app_id == app.id and &1.report_date == @day))

      assert Enum.all?(
               facts,
               &(is_nil(&1.developer_proceeds) and is_nil(&1.proceeds_total) and is_nil(&1.proceeds_currency))
             )

      assert facts |> Enum.map(& &1.product_kind) |> Enum.frequencies() == %{
               "download" => 3,
               "iap" => 1,
               "subscription" => 2
             }

      assert facts |> Enum.map(& &1.subscription) |> Enum.frequencies() == %{nil => 4, "new" => 1, "renew" => 1}

      days = daily(tenant)
      assert Enum.all?(days, &(is_nil(&1.proceeds) and is_nil(&1.refund_proceeds) and &1.proceeds_currency == ""))
      assert Enum.all?(days, &(&1.platform == "android" and &1.app_id == app.id))

      download_eur = Enum.find(days, &(&1.kind == "download" and &1.customer_currency == "EUR"))
      # one charge and one refund of 1.00 EUR in Germany: units net 0, gross 1, refunds 1, billing net 0
      assert %{units: 0, gross_units: 1, refund_units: 1, transactions: 2} = download_eur
      assert Decimal.equal?(download_eur.customer_total, 0)

      yen = Enum.find(days, &(&1.customer_currency == "JPY"))
      assert yen.units == 1 and Decimal.equal?(yen.customer_total, 1100)

      usd = Enum.find(days, &(&1.customer_currency == "USD"))
      assert usd.kind == "iap" and Decimal.equal?(usd.customer_total, "2.99")

      assert length(days) == length(Enum.uniq_by(days, &{&1.country_code, &1.kind, &1.customer_currency}))
    end

    test "products are discovered per SKU with kind and the package as parent", %{
      tenant: tenant,
      source: source,
      app: app
    } do
      import_sales(tenant, source, sales_day_rows(@day))
      products = tenant |> rows(SalesProduct) |> Map.new(&{&1.sku, &1})

      assert %{kind: "app", parent_sku: nil, app_id: app_id} = products[package()]
      assert app_id == app.id
      assert %{kind: "iap", parent_sku: parent, first_seen_on: @day} = products["pulse.pro"]
      assert parent == package()
      assert products["pulse.monthly"].kind == "subscription"
    end

    test "rows of unknown packages stay unassigned (app_id nil) and are not aggregated; relink assigns them later",
         %{tenant: tenant, source: source, app: app} do
      other = sales_row(@day, %{"Product ID" => "com.other.app", "SKU ID" => "com.other.app"})
      {:ok, _} = import_sales(tenant, source, [other, sales_row(@day)])

      assert tenant |> rows(SalesFact) |> Enum.map(& &1.app_id) |> Enum.sort() == Enum.sort([nil, app.id])
      assert length(daily(tenant)) == 1

      other_app =
        ReviewRelay.Fixtures.app_fixture(tenant, %{
          google_package_name: "com.other.app",
          google_play_connection_id: source.google_play_connection_id
        })

      assert Importer.relink_google(tenant.id, source) == 1
      assert tenant |> rows(SalesFact) |> Enum.map(& &1.app_id) |> Enum.sort() == Enum.sort([app.id, other_app.id])
      assert length(daily(tenant)) == 2
    end
  end

  describe "idempotency, corrections and failures" do
    test "the same change token writes nothing; a new token replaces the month (days that vanish vanish)",
         %{tenant: tenant, source: source} do
      other_day = ~D[2026-10-16]
      {:ok, _} = import_sales(tenant, source, [sales_row(@day), sales_row(other_day)])
      before = tenant |> rows(SalesFact) |> Enum.map(& &1.id) |> Enum.sort()
      assert length(daily(tenant)) == 2

      assert {:ok, %{outcome: :unchanged}} = import_sales(tenant, source, [sales_row(@day)], "t1")
      assert tenant |> rows(SalesFact) |> Enum.map(& &1.id) |> Enum.sort() == before

      assert {:ok, %{outcome: :corrected, import: imp}} =
               import_sales(tenant, source, [sales_row(@day, %{"Charged Amount" => "2.00"})], "t2")

      assert imp.revision == 2 and imp.checksum == "t2"
      assert [fact] = rows(tenant, SalesFact)
      assert Decimal.equal?(fact.customer_total, "2.00")
      assert [day] = daily(tenant)
      assert day.report_date == @day and Decimal.equal?(day.customer_total, "2.00")
      assert length(rows(tenant, SalesImport)) == 1
    end

    test "an unreadable report writes nothing, records a sanitised error and keeps the earlier import",
         %{tenant: tenant, source: source} do
      {:ok, _} = import_sales(tenant, source, [sales_row(@day)])

      bad =
        Importer.import_google(tenant.id, source, info("google_sales", "salesreport_202610.zip", "t9"), [
          "Order Number\nx\n"
        ])

      assert {:error,
              {:invalid_report, "missing column order charged date, financial status, product id, charged amount"}} =
               bad

      assert length(rows(tenant, SalesFact)) == 1
      assert [imp] = rows(tenant, SalesImport)
      assert imp.status == "complete" and imp.checksum == "t1"
      assert imp.last_error =~ "gp_invalid_report: The report has an unexpected format"
      refute imp.last_error =~ "Order Number"
    end

    test "a first import that cannot be parsed is recorded as failed with a retry time", %{
      tenant: tenant,
      source: source
    } do
      assert {:error, {:invalid_report, _}} =
               Importer.import_google(tenant.id, source, info("google_sales", "salesreport_202610.zip", "t1"), ["junk"])

      assert [%{status: "error", attempts: 1, next_attempt_at: %DateTime{}}] = rows(tenant, SalesImport)
      assert rows(tenant, SalesFact) == []
    end

    test "a row delivered by another file is skipped instead of failing the import", %{tenant: tenant, source: source} do
      row = sales_row(@day, %{"Order Number" => "GPA.same", "Order Charged Timestamp" => "1"})

      {:ok, _} =
        Importer.import_google(tenant.id, source, info("google_sales", "salesreport_202610.zip", "a"), [
          sales_csv([row])
        ])

      assert {:ok, %{outcome: :imported}} =
               Importer.import_google(tenant.id, source, info("google_sales", "salesreport_202610_b.zip", "b"), [
                 sales_csv([row])
               ])

      assert length(rows(tenant, SalesFact)) == 1
    end
  end

  describe "earnings" do
    test "become finance lines of store google_play, separated by transaction type and replaced as a whole",
         %{tenant: tenant, source: source, app: app} do
      body = earnings_csv(earnings_month_rows(@day))
      i = info("google_earnings", "earnings_202610.zip", "e1")
      assert {:ok, %{outcome: :imported, rows: 5}} = Importer.import_google(tenant.id, source, i, [body])

      lines = rows(tenant, SalesFinanceLine)
      assert length(lines) == 5
      assert Enum.all?(lines, &(&1.store == "google_play" and &1.region_code == "GP" and &1.fiscal_month == "2026-10"))

      assert lines |> Enum.map(& &1.transaction_type) |> Enum.frequencies() == %{
               "Charge" => 2,
               "Google fee" => 1,
               "Tax" => 1,
               "Charge refund" => 1
             }

      assert Enum.all?(lines, &(&1.app_id == app.id and &1.partner_share_currency == "EUR"))

      assert {:ok, %{outcome: :unchanged}} = Importer.import_google(tenant.id, source, i, [body])

      short = earnings_csv([earnings_row(@day)])
      assert {:ok, %{outcome: :corrected}} = Importer.import_google(tenant.id, source, %{i | token: "e2"}, [short])
      assert length(rows(tenant, SalesFinanceLine)) == 1
    end

    test "apple finance lines keep store apple", %{tenant: tenant, source: source} do
      Importer.import_google(tenant.id, source, info("google_earnings", "earnings_202610.zip", "e1"), [
        earnings_csv([earnings_row(@day)])
      ])

      assert [%{store: "google_play"}] = rows(tenant, SalesFinanceLine)
      line = ReviewRelay.SalesFixtures.finance_line_fixture(tenant, source, nil, %{})
      assert line.store == "apple"
    end
  end

  describe "installs" do
    test "overview and country files fill engagement rows with the app; device is nil", %{
      tenant: tenant,
      source: source,
      app: app
    } do
      overview = utf16le(installs_overview_csv([installs_overview_row(@day), installs_overview_row(~D[2026-10-16])]))
      country = utf16le(installs_country_csv([installs_country_row(@day, "DE"), installs_country_row(@day, "US")]))

      ov =
        info("google_installs", "installs_#{package()}_202610_overview.csv", "o1", %{
          package: package(),
          source_type: "overview"
        })

      co =
        info("google_installs", "installs_#{package()}_202610_country.csv", "c1", %{
          package: package(),
          source_type: "country"
        })

      assert {:ok, %{outcome: :imported, rows: 12}} = Importer.import_google(tenant.id, source, ov, [overview])
      assert {:ok, %{outcome: :imported, rows: 10}} = Importer.import_google(tenant.id, source, co, [country])

      all = rows(tenant, SalesEngagement)
      assert Enum.all?(all, &(&1.app_id == app.id and is_nil(&1.device) and is_nil(&1.unique_count)))

      assert all
             |> Enum.filter(&(&1.source_type == "overview" and &1.measure == "install_user"))
             |> Enum.map(& &1.count) == [10, 10]

      assert all
             |> Enum.filter(&(&1.source_type == "country"))
             |> Enum.map(& &1.territory)
             |> Enum.uniq()
             |> Enum.sort() == ["DE", "US"]

      assert {:ok, %{outcome: :corrected}} =
               Importer.import_google(tenant.id, source, %{ov | token: "o2"}, [
                 utf16le(installs_overview_csv([installs_overview_row(@day)]))
               ])

      assert all |> length() > length(rows(tenant, SalesEngagement))
      assert length(Enum.filter(rows(tenant, SalesEngagement), &(&1.source_type == "overview"))) == 6
    end

    test "a package without an app is refused before anything is written", %{tenant: tenant, source: source} do
      i =
        info("google_installs", "installs_com.nobody_202610_overview.csv", "o1", %{
          package: "com.nobody",
          source_type: "overview"
        })

      body = installs_overview_csv([installs_overview_row(@day, %{"Package Name" => "com.nobody"})])

      assert {:error, {:invalid_report, "no app uses this package name"}} =
               Importer.import_google(tenant.id, source, i, [body])

      assert rows(tenant, SalesImport) == [] and rows(tenant, SalesEngagement) == []
    end

    test "imports whose rows vanished with a deleted app are reset so they import again", %{
      tenant: tenant,
      source: source,
      app: app
    } do
      i =
        info("google_installs", "installs_#{package()}_202610_overview.csv", "o1", %{
          package: package(),
          source_type: "overview"
        })

      {:ok, _} = Importer.import_google(tenant.id, source, i, [installs_overview_csv([installs_overview_row(@day)])])
      Ash.destroy!(app, ReviewRelay.Tenancy.system_opts(tenant.id))

      assert rows(tenant, SalesEngagement) == []
      assert Importer.reset_orphaned_installs(tenant.id, source.id) == 1
      assert rows(tenant, SalesImport) == []
    end
  end
end
