defmodule MetriOwl.Sales.ImporterTest do
  use MetriOwl.DataCase, async: false

  import MetriOwl.SalesAppleFixtures

  alias MetriOwl.Sales.{Aggregates, Importer}
  alias MetriOwl.Sales.Apple.AnalyticsReports

  alias MetriOwl.Sales.{
    SalesDaily,
    SalesEngagement,
    SalesFact,
    SalesFinanceLine,
    SalesImport,
    SalesProduct,
    SalesSubscriptionEvent,
    SalesSubscriptionState
  }

  @day ~D[2026-11-02]

  setup do
    tenant = TestTenants.a()
    Map.put(setup_source(tenant), :tenant, tenant)
  end

  defp rows(tenant, resource), do: Ash.read!(resource, MetriOwl.Tenancy.system_opts(tenant.id))
  defp day_body(day \\ @day), do: day |> sales_day_rows() |> sales_tsv()

  describe "sales: replace by day" do
    test "imports a varied day with facts, products and the daily aggregation", %{
      tenant: tenant,
      source: source,
      app: app
    } do
      assert {:ok, %{outcome: :imported, rows: 10, import: imp}} =
               Importer.import_sales(tenant.id, source, @day, day_body())

      assert imp.status == "complete" and imp.revision == 1 and imp.row_count == 10
      assert imp.checksum =~ ~r/\A[0-9a-f]{64}\z/ and imp.byte_size == byte_size(day_body())

      facts = rows(tenant, SalesFact)
      assert length(facts) == 10
      assert Enum.all?(facts, &(&1.app_id == app.id and &1.report_date == @day and &1.import_id == imp.id))

      assert facts |> Enum.map(& &1.product_kind) |> Enum.frequencies() == %{
               "download" => 5,
               "redownload" => 1,
               "update" => 1,
               "iap" => 1,
               "subscription" => 2
             }

      paid = Enum.find(facts, &(&1.units == 2 and &1.product_type_identifier == "1"))

      assert paid.platform == "ios" and Decimal.equal?(paid.proceeds_total, "1.40") and
               Decimal.equal?(paid.customer_total, "1.98")

      assert Decimal.equal?(paid.developer_proceeds, "0.70") and paid.proceeds_currency == "EUR"
    end

    test "discovers products and maps apps by Apple Identifier and in-app purchases through the parent", %{
      tenant: tenant,
      source: source,
      app: app
    } do
      {:ok, _} = Importer.import_sales(tenant.id, source, @day, day_body())
      products = tenant |> rows(SalesProduct) |> Map.new(&{&1.sku, &1})
      assert products["com.example.pulse"].kind == "app" and products["com.example.pulse"].app_id == app.id

      assert products["com.example.pulse"].apple_identifier == apple_id() and
               products["com.example.pulse"].title == "Pulse"

      assert products["pulse.pro"].kind == "iap" and products["pulse.pro"].parent_sku == "com.example.pulse"
      assert products["pulse.pro"].app_id == app.id
      assert products["pulse.monthly"].kind == "subscription" and products["pulse.monthly"].app_id == app.id
      assert products["pulse.monthly"].first_seen_on == @day and products["pulse.monthly"].last_seen_on == @day

      {:ok, _} = Importer.import_sales(tenant.id, source, Date.add(@day, -1), day_body(Date.add(@day, -1)))
      {:ok, _} = Importer.import_sales(tenant.id, source, Date.add(@day, 1), day_body(Date.add(@day, 1)))
      product = tenant |> rows(SalesProduct) |> Enum.find(&(&1.sku == "com.example.pulse"))
      assert product.first_seen_on == Date.add(@day, -1) and product.last_seen_on == Date.add(@day, 1)
      assert tenant |> rows(SalesProduct) |> length() == 3
    end

    test "sales_daily keeps currencies apart and shows refunds in their own columns", %{tenant: tenant, source: source} do
      {:ok, _} = Importer.import_sales(tenant.id, source, @day, day_body())
      daily = rows(tenant, SalesDaily)
      assert Enum.all?(daily, &(&1.report_date == @day))

      eur = Enum.find(daily, &(&1.kind == "download" and &1.country_code == "DE" and &1.proceeds_currency == "EUR"))
      assert eur.units == 1 and eur.gross_units == 2 and eur.refund_units == 1 and eur.transactions == 2
      assert Decimal.equal?(eur.proceeds, "0.70") and Decimal.equal?(eur.refund_proceeds, "0.70")
      assert Decimal.equal?(eur.customer_total, "0.99")

      usd = Enum.find(daily, &(&1.kind == "download" and &1.proceeds_currency == "USD"))
      assert usd.country_code == "US" and usd.units == 3 and Decimal.equal?(usd.proceeds, "2.10")
      jpy = Enum.find(daily, &(&1.proceeds_currency == "JPY"))
      assert Decimal.equal?(jpy.proceeds, "280.0000") and jpy.country_code == "JP"

      free = Enum.find(daily, &(&1.kind == "download" and &1.proceeds_currency == ""))
      assert free.units == 40 and Decimal.equal?(free.proceeds, 0) and Decimal.equal?(free.customer_total, 0)

      assert Enum.find(daily, &(&1.kind == "redownload")).units == 5
      assert Enum.find(daily, &(&1.kind == "update")).units == 11
      assert Decimal.equal?(Enum.find(daily, &(&1.kind == "iap")).proceeds, "4.20")
      assert Enum.find(daily, &(&1.kind == "subscription")).units == 7
      assert length(daily) == 8
    end

    test "customer billing in another currency than the proceeds is kept in its own currency, never dropped", %{
      tenant: tenant,
      source: source
    } do
      # Apple pays proceeds of some storefronts in USD while the customer is billed in the local currency.
      body =
        sales_tsv([
          sales_row(@day),
          sales_row(@day, %{
            "Units" => "3",
            "Developer Proceeds" => "0.70",
            "Customer Price" => "1500",
            "Customer Currency" => "NGN",
            "Currency of Proceeds" => "USD",
            "Country Code" => "NG"
          }),
          sales_row(@day, %{
            "Units" => "2",
            "Developer Proceeds" => "0.70",
            "Customer Price" => "0.99",
            "Customer Currency" => "USD",
            "Currency of Proceeds" => "USD",
            "Country Code" => "NG"
          })
        ])

      {:ok, _} = Importer.import_sales(tenant.id, source, @day, body)
      daily = rows(tenant, SalesDaily)
      ng = daily |> Enum.filter(&(&1.country_code == "NG")) |> Map.new(&{&1.customer_currency, &1})

      assert Decimal.equal?(ng["NGN"].customer_total, "4500")
      assert Decimal.equal?(ng["NGN"].proceeds, "2.10") and ng["NGN"].proceeds_currency == "USD"
      # same currency: stays "" (= the currency of proceeds), as before
      assert Decimal.equal?(ng[""].customer_total, "1.98") and Decimal.equal?(ng[""].proceeds, "1.40")
      assert Enum.find(daily, &(&1.country_code == "DE")).customer_currency == ""

      admin = MetriOwl.SalesFixtures.actor_for(tenant, "admin")
      filters = MetriOwl.Sales.Filters.normalize_filters(%{from: @day, to: @day}, today: Date.add(@day, 2))
      %{kpis: %{current: current}} = MetriOwl.Sales.Metrics.overview(admin, filters, today: Date.add(@day, 2))
      assert Decimal.equal?(current.revenue["NGN"], "4500")
      assert Decimal.equal?(current.revenue["USD"], "1.98")
      assert Decimal.equal?(current.proceeds["USD"], "3.50")
      assert current.units_sold == 7

      # the product breakdown (from the facts) never adds NGN amounts to USD
      [product] = MetriOwl.Sales.Metrics.by_product(admin, filters, today: Date.add(@day, 2))
      assert Decimal.equal?(product.revenue["NGN"], "4500")
      assert Decimal.equal?(product.revenue["USD"], "1.98")
      assert Decimal.equal?(product.revenue["EUR"], "1.98")
    end

    test "re-importing identical data changes nothing", %{tenant: tenant, source: source} do
      {:ok, %{import: first}} = Importer.import_sales(tenant.id, source, @day, day_body())
      facts = rows(tenant, SalesFact)
      daily = rows(tenant, SalesDaily)

      assert {:ok, %{outcome: :unchanged, import: again}} = Importer.import_sales(tenant.id, source, @day, day_body())
      assert again.id == first.id and again.revision == 1

      assert Enum.sort(Enum.map(rows(tenant, SalesFact), &{&1.id, &1.updated_at})) ==
               Enum.sort(Enum.map(facts, &{&1.id, &1.updated_at}))

      assert Enum.sort(Enum.map(rows(tenant, SalesDaily), &{&1.id, &1.units})) ==
               Enum.sort(Enum.map(daily, &{&1.id, &1.units}))

      assert length(rows(tenant, SalesImport)) == 1
    end

    test "a corrected report replaces the day and bumps the revision", %{tenant: tenant, source: source} do
      {:ok, _} = Importer.import_sales(tenant.id, source, @day, day_body())
      old_ids = tenant |> rows(SalesFact) |> MapSet.new(& &1.id)

      corrected =
        sales_tsv([
          sales_row(@day, %{"Units" => "9"}),
          sales_row(@day, %{"Product Type Identifier" => "3", "Units" => "1", "Developer Proceeds" => "0"})
        ])

      assert {:ok, %{outcome: :corrected, rows: 2, import: imp}} =
               Importer.import_sales(tenant.id, source, @day, corrected)

      assert imp.revision == 2 and imp.row_count == 2

      facts = rows(tenant, SalesFact)
      assert length(facts) == 2 and MapSet.disjoint?(old_ids, MapSet.new(facts, & &1.id))
      assert facts |> Enum.map(& &1.units) |> Enum.sort() == [1, 9]
      daily = rows(tenant, SalesDaily)
      assert daily |> Enum.map(& &1.units) |> Enum.sort() == [1, 9]

      # and a third, identical delivery is again a no-op
      assert {:ok, %{outcome: :unchanged}} = Importer.import_sales(tenant.id, source, @day, corrected)
      assert %{revision: 2} = hd(rows(tenant, SalesImport))
    end

    test "other days are untouched by a replacement", %{tenant: tenant, source: source} do
      other = Date.add(@day, -1)
      {:ok, _} = Importer.import_sales(tenant.id, source, other, day_body(other))
      before = tenant |> rows(SalesFact) |> Enum.filter(&(&1.report_date == other)) |> Enum.map(& &1.id) |> Enum.sort()

      {:ok, _} = Importer.import_sales(tenant.id, source, @day, day_body())
      {:ok, _} = Importer.import_sales(tenant.id, source, @day, sales_tsv([sales_row(@day)]))

      after_ids =
        tenant |> rows(SalesFact) |> Enum.filter(&(&1.report_date == other)) |> Enum.map(& &1.id) |> Enum.sort()

      assert before == after_ids
      assert tenant |> rows(SalesDaily) |> Enum.count(&(&1.report_date == other)) == 8
    end

    test "an empty day (header only) replaces the old rows and leaves no zero rows", %{tenant: tenant, source: source} do
      {:ok, _} = Importer.import_sales(tenant.id, source, @day, day_body())
      assert {:ok, %{outcome: :corrected, rows: 0}} = Importer.import_sales(tenant.id, source, @day, sales_tsv([]))
      assert rows(tenant, SalesFact) == []
      assert rows(tenant, SalesDaily) == []
    end

    test "unexpected headers write nothing and keep an earlier import", %{tenant: tenant, source: source} do
      {:ok, _} = Importer.import_sales(tenant.id, source, @day, day_body())
      bad = String.replace(day_body(), "Developer Proceeds", "Proceeds")

      assert {:error, {:invalid_report, "missing column developer proceeds"}} =
               Importer.import_sales(tenant.id, source, @day, bad)

      assert length(rows(tenant, SalesFact)) == 10
      assert [%{status: "complete", revision: 1, last_error: "invalid_report: " <> _}] = rows(tenant, SalesImport)

      fresh = Date.add(@day, -3)
      assert {:error, {:invalid_report, _}} = Importer.import_sales(tenant.id, source, fresh, "<html>oops</html>")
      failed = tenant |> rows(SalesImport) |> Enum.find(&(&1.period_start == fresh))
      assert failed.status == "error" and failed.attempts == 1 and failed.next_attempt_at
      assert Enum.all?(rows(tenant, SalesFact), &(&1.report_date == @day))
    end

    test "a report with an absurd value is refused and the day stays as it was", %{tenant: tenant, source: source} do
      {:ok, _} = Importer.import_sales(tenant.id, source, @day, day_body())
      # beyond numeric(18,4): the parser refuses it before anything is written (rollback itself: security tests)
      broken = sales_tsv([sales_row(@day, %{"Customer Price" => "99999999999999999999.99"})])

      assert {:error, {:invalid_report, _}} = Importer.import_sales(tenant.id, source, @day, broken)
      assert length(rows(tenant, SalesFact)) == 10
      assert length(rows(tenant, SalesDaily)) == 8
      assert [%{revision: 1, checksum: checksum}] = rows(tenant, SalesImport)
      assert checksum == :sha256 |> :crypto.hash(day_body()) |> Base.encode16(case: :lower)
    end

    test "unmatched app rows keep app_id nil, are not aggregated and are linked later", %{
      tenant: tenant,
      source: source,
      app: app
    } do
      body =
        sales_tsv([
          sales_row(@day, %{"Apple Identifier" => "999", "SKU" => "other.app"}),
          sales_row(@day, %{
            "SKU" => "pulse.pro",
            "Product Type Identifier" => "IA1",
            "Parent Identifier" => "other.app",
            "Apple Identifier" => "5"
          })
        ])

      {:ok, _} = Importer.import_sales(tenant.id, source, @day, body)

      assert tenant |> rows(SalesFact) |> Enum.all?(&is_nil(&1.app_id))
      assert rows(tenant, SalesDaily) == []
      assert tenant |> rows(SalesProduct) |> Enum.all?(&is_nil(&1.app_id))

      # the app list gets the Apple ID later (app sync)
      other = Ash.get!(MetriOwl.Reviews.App, app.id, MetriOwl.Tenancy.system_opts(tenant.id))

      other
      |> Ash.Changeset.for_update(:update, %{apple_id: "999"})
      |> Ash.update!(MetriOwl.Tenancy.system_opts(tenant.id))

      assert Importer.relink(tenant.id, source) == 2
      assert tenant |> rows(SalesFact) |> Enum.all?(&(&1.app_id == app.id))
      assert tenant |> rows(SalesDaily) |> Enum.map(& &1.kind) |> Enum.sort() == ["download", "iap"]
      assert Importer.relink(tenant.id, source) == 0
    end

    test "about ten thousand rows of a day are written in chunks", %{tenant: tenant, source: source, app: app} do
      big =
        for n <- 1..10_000 do
          sales_row(@day, %{"Units" => "#{rem(n, 5) + 1}", "Country Code" => "C#{rem(n, 90)}", "Version" => "v#{n}"})
        end

      assert {:ok, %{rows: 10_000}} = Importer.import_sales(tenant.id, source, @day, sales_tsv(big))
      assert tenant |> rows(SalesFact) |> length() == 10_000
      assert tenant |> rows(SalesDaily) |> Enum.map(& &1.app_id) |> Enum.uniq() == [app.id]
    end

    test "tenants are isolated", %{tenant: tenant, source: source} do
      {:ok, _} = Importer.import_sales(tenant.id, source, @day, day_body())
      other = TestTenants.b()
      assert rows(other, SalesFact) == []
      assert rows(other, SalesDaily) == []
      assert rows(other, SalesImport) == []
    end
  end

  describe "import states" do
    test "404 on a recent day stays pending with a retry time, old days become not_available", %{
      tenant: tenant,
      source: source
    } do
      spec = Importer.daily_spec("sales", @day)
      imp = Importer.mark_not_available(tenant.id, source, spec, final: false, retry_in: 3600)

      assert imp.status == "pending" and imp.attempts == 1 and
               DateTime.diff(imp.next_attempt_at, DateTime.utc_now()) > 3000

      final = Importer.mark_not_available(tenant.id, source, spec, final: true)
      assert final.status == "not_available" and final.next_attempt_at == nil and final.attempts == 2
      assert rows(tenant, SalesFact) == []

      # data arriving later turns it into a normal first import (not a correction)
      assert {:ok, %{outcome: :imported, import: done}} = Importer.import_sales(tenant.id, source, @day, day_body())
      assert done.id == final.id and done.status == "complete" and done.revision == 1 and done.attempts == 0
    end

    test "a 404 never degrades a complete import", %{tenant: tenant, source: source} do
      {:ok, _} = Importer.import_sales(tenant.id, source, @day, day_body())
      imp = Importer.mark_not_available(tenant.id, source, Importer.daily_spec("sales", @day), final: true)
      assert imp.status == "complete"
      assert length(rows(tenant, SalesFact)) == 10
    end

    test "failures are recorded with a sanitised code and a back-off", %{tenant: tenant, source: source} do
      spec = Importer.daily_spec("sales", @day)
      one = Importer.mark_failed(tenant.id, source, spec, {:upstream, 503})

      assert one.status == "error" and
               one.last_error ==
                 "upstream: " <>
                   "Apple is temporarily unreachable or returned a server error. The import will be retried. (HTTP 503)"

      two = Importer.mark_failed(tenant.id, source, spec, {:partial, 1, 3})
      assert two.status == "partial" and two.attempts == 2
      assert DateTime.diff(two.next_attempt_at, DateTime.utc_now()) > 5 * 3600
    end
  end

  describe "other report kinds" do
    test "subscription events and states are replaced per day and idempotent", %{
      tenant: tenant,
      source: source,
      app: app
    } do
      events = sub_event_tsv([sub_event_row(@day), sub_event_row(@day, %{"Event" => "Cancel", "Quantity" => "2"})])

      assert {:ok, %{outcome: :imported, rows: 2}} =
               Importer.import_subscription_events(tenant.id, source, @day, events)

      assert {:ok, %{outcome: :unchanged}} = Importer.import_subscription_events(tenant.id, source, @day, events)
      stored = rows(tenant, SalesSubscriptionEvent)
      assert length(stored) == 2 and Enum.all?(stored, &(&1.app_id == app.id and &1.event_date == @day))
      assert Enum.find(stored, &(&1.event == "Cancel")).quantity == 2

      assert {:ok, %{outcome: :corrected}} =
               Importer.import_subscription_events(
                 tenant.id,
                 source,
                 @day,
                 sub_event_tsv([sub_event_row(@day, %{"Quantity" => "9"})])
               )

      assert [%{quantity: 9}] = rows(tenant, SalesSubscriptionEvent)

      states = sub_state_tsv([sub_state_row(), sub_state_row(%{"Country" => "AT", "Subscribers" => "2"})])
      assert {:ok, %{rows: 2}} = Importer.import_subscription_states(tenant.id, source, @day, states)
      assert {:ok, %{outcome: :unchanged}} = Importer.import_subscription_states(tenant.id, source, @day, states)

      assert tenant |> rows(SalesSubscriptionState) |> Enum.map(&{&1.country_code, &1.subscribers}) |> Enum.sort() == [
               {"AT", 2},
               {"DE", 13}
             ]
    end

    test "finance lines are stored per fiscal month and region", %{tenant: tenant, source: source, app: app} do
      body =
        finance_tsv([
          finance_row(),
          finance_row(%{"Country Of Sale" => "AT", "Quantity" => "2", "Extended Partner Share" => "1.40"})
        ])

      assert {:ok, %{outcome: :imported, rows: 2, import: imp}} =
               Importer.import_finance(tenant.id, source, "2026-10", "ZZ", body)

      assert imp.kind == "finance" and imp.frequency == "MONTHLY" and imp.period_start == ~D[2026-10-01] and
               imp.period_end == ~D[2026-10-31]

      assert imp.discriminator == "ZZ"
      assert {:ok, %{outcome: :unchanged}} = Importer.import_finance(tenant.id, source, "2026-10", "ZZ", body)

      lines = rows(tenant, SalesFinanceLine)

      assert length(lines) == 2 and
               Enum.all?(lines, &(&1.app_id == app.id and &1.fiscal_month == "2026-10" and &1.region_code == "ZZ"))

      assert Decimal.equal?(Enum.find(lines, &(&1.country_of_sale == "AT")).extended_partner_share, "1.40")

      assert {:error, {:invalid_report, _}} =
               Importer.import_finance(tenant.id, source, "2026-09", "ZZ", finance_tsv([finance_row()], total_rows: 9))

      assert length(rows(tenant, SalesFinanceLine)) == 2
    end

    test "finance lines of subscriptions get the app of their product", %{tenant: tenant, source: source, app: app} do
      MetriOwl.SalesFixtures.product_fixture(tenant, source, app, %{
        sku: "pulse.monthly",
        apple_identifier: "501",
        kind: "subscription"
      })

      body =
        finance_tsv([
          finance_row(%{"Apple Identifier" => "501", "Vendor Identifier" => "pulse.renamed", "Title" => "Monatlich"}),
          finance_row(%{"Apple Identifier" => "", "Vendor Identifier" => "pulse.monthly", "Title" => "Monatlich"}),
          finance_row(%{"Apple Identifier" => "777", "Vendor Identifier" => "unknown", "Title" => "Jährlich"})
        ])

      assert {:ok, %{rows: 3}} = Importer.import_finance(tenant.id, source, "2026-10", "ZZ", body)

      assert tenant |> rows(SalesFinanceLine) |> Map.new(&{&1.sku, &1.app_id}) ==
               %{"pulse.renamed" => app.id, "pulse.monthly" => app.id, "unknown" => nil}
    end

    test "relink assigns stored finance lines once their product is known, only within the source", %{
      tenant: tenant,
      source: source,
      app: app
    } do
      other_app = MetriOwl.Fixtures.app_fixture(tenant)
      other_source = MetriOwl.SalesFixtures.source_fixture(tenant)
      line = &MetriOwl.SalesFixtures.finance_line_fixture(tenant, &1, nil, &2)

      line.(source, %{sku: "pulse.monthly", apple_identifier: "501", fiscal_month: "2026-08"})
      line.(source, %{sku: "pulse.yearly", apple_identifier: nil, fiscal_month: "2026-09"})
      line.(source, %{sku: "unknown", apple_identifier: "777", fiscal_month: "2026-10"})
      line.(other_source, %{sku: "pulse.monthly", apple_identifier: "501", fiscal_month: "2026-11"})

      # the Apple ID wins over a product of another app with the same SKU
      MetriOwl.SalesFixtures.product_fixture(tenant, source, app, %{sku: "501-product", apple_identifier: "501"})

      MetriOwl.SalesFixtures.product_fixture(tenant, source, other_app, %{sku: "pulse.monthly", apple_identifier: "502"})

      MetriOwl.SalesFixtures.product_fixture(tenant, source, app, %{sku: "pulse.yearly", apple_identifier: "503"})

      Importer.relink(tenant.id, source)

      assert tenant |> rows(SalesFinanceLine) |> Map.new(&{&1.fiscal_month, &1.app_id}) ==
               %{"2026-08" => app.id, "2026-09" => app.id, "2026-10" => nil, "2026-11" => nil}
    end
  end

  describe "analytics engagement: replace, not merge" do
    setup %{app: app} do
      %{target: %{id: app.id, apple_id: apple_id()}}
    end

    defp fetched(rows, n) do
      {:ok, %{rows: raw}} = AnalyticsReports.parse_discovery(discovery_tsv(rows))

      %{
        rows: AnalyticsReports.aggregate(raw),
        raw_rows: length(raw),
        checksum: "c#{n}",
        bytes: 10,
        segments: 1
      }
    end

    defp engagement(tenant),
      do: tenant |> rows(SalesEngagement) |> Enum.sort_by(&{Date.to_gregorian_days(&1.metric_date), &1.territory})

    test "a newer instance replaces the days it covers, including rows Apple now withholds", %{
      tenant: tenant,
      source: source,
      target: target
    } do
      d1 = ~D[2026-11-01]

      first =
        fetched(
          [
            discovery_row(d1, %{"Territory" => "DE", "Counts" => "100"}),
            discovery_row(d1, %{"Territory" => "AT", "Counts" => "20", "Unique Counts" => "15"})
          ],
          1
        )

      assert {:ok, %{outcome: :imported, rows: 2}} =
               Importer.import_engagement(
                 tenant.id,
                 source,
                 target,
                 "discovery",
                 %{id: "i1", processing_date: ~D[2026-11-02]},
                 first
               )

      assert [%{territory: "AT", count: 20}, %{territory: "DE", count: 100}] = engagement(tenant)

      second = fetched([discovery_row(d1, %{"Territory" => "DE", "Counts" => "120"})], 2)

      assert {:ok, %{outcome: :imported}} =
               Importer.import_engagement(
                 tenant.id,
                 source,
                 target,
                 "discovery",
                 %{id: "i2", processing_date: ~D[2026-11-03]},
                 second
               )

      assert [%{territory: "DE", count: 120}] = engagement(tenant)
    end

    test "an older instance never overwrites newer data, other days are filled", %{
      tenant: tenant,
      source: source,
      target: target
    } do
      d1 = ~D[2026-11-01]
      d2 = ~D[2026-10-31]
      newer = fetched([discovery_row(d1, %{"Counts" => "120"})], 1)

      {:ok, _} =
        Importer.import_engagement(
          tenant.id,
          source,
          target,
          "discovery",
          %{id: "i-new", processing_date: ~D[2026-11-03]},
          newer
        )

      older = fetched([discovery_row(d1, %{"Counts" => "50"}), discovery_row(d2, %{"Counts" => "70"})], 2)

      {:ok, _} =
        Importer.import_engagement(
          tenant.id,
          source,
          target,
          "discovery",
          %{id: "i-old", processing_date: ~D[2026-11-02]},
          older
        )

      assert [%{metric_date: ^d2, count: 70}, %{metric_date: ^d1, count: 120}] = engagement(tenant)
    end

    test "another measure family of the same day is not touched", %{tenant: tenant, source: source, target: target} do
      d1 = ~D[2026-11-01]
      {:ok, %{rows: raw}} = AnalyticsReports.parse_downloads(downloads_tsv([downloads_row(d1)]))

      downloads = %{
        rows: AnalyticsReports.aggregate(raw),
        raw_rows: 1,
        checksum: "dl",
        bytes: 1,
        segments: 1
      }

      {:ok, _} =
        Importer.import_engagement(
          tenant.id,
          source,
          target,
          "downloads",
          %{id: "d1", processing_date: ~D[2026-11-02]},
          downloads
        )

      {:ok, _} =
        Importer.import_engagement(
          tenant.id,
          source,
          target,
          "discovery",
          %{id: "e1", processing_date: ~D[2026-11-02]},
          fetched([discovery_row(d1)], 1)
        )

      assert tenant |> engagement() |> Enum.map(& &1.measure) |> Enum.sort() == ["first_time_download", "impression"]
    end

    test "the same instance twice is a no-op", %{tenant: tenant, source: source, target: target} do
      data = fetched([discovery_row(~D[2026-11-01])], 1)
      instance = %{id: "i1", processing_date: ~D[2026-11-02]}
      {:ok, _} = Importer.import_engagement(tenant.id, source, target, "discovery", instance, data)

      assert {:ok, %{outcome: :unchanged}} =
               Importer.import_engagement(tenant.id, source, target, "discovery", instance, data)

      assert length(rows(tenant, SalesEngagement)) == 1
    end
  end

  describe "Aggregates.rebuild/3" do
    test "rebuilds from facts, tolerates unsorted duplicate dates and removes emptied days", %{
      tenant: tenant,
      source: source
    } do
      {:ok, _} = Importer.import_sales(tenant.id, source, @day, day_body())
      assert :ok = Aggregates.rebuild(tenant.id, source.id, [])
      assert :ok = Aggregates.rebuild(tenant.id, source.id, [@day, Date.add(@day, -5), @day])
      assert length(rows(tenant, SalesDaily)) == 8

      Ecto.Adapters.SQL.query!(MetriOwl.Repo, "DELETE FROM #{MetriOwl.Tenancy.prefix(tenant.id)}.sales_facts", [])
      assert :ok = Aggregates.rebuild(tenant.id, source.id, [@day])
      assert rows(tenant, SalesDaily) == []
    end
  end
end
