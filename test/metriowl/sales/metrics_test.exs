defmodule MetriOwl.Sales.MetricsTest do
  use MetriOwl.DataCase

  import MetriOwl.SalesIntelFixtures

  alias MetriOwl.Sales.Metrics
  alias MetriOwl.{SalesFixtures, TestTenants}

  @week_from ~D[2026-10-26]
  @week_to ~D[2026-11-01]
  @opts [today: ~D[2026-11-04]]

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant, %{name: "Alpha", apple_id: "111"})
    other = app_fixture(tenant, %{name: "Beta", apple_id: "222"})
    source = source!(tenant)
    admin = SalesFixtures.actor_for(tenant, "admin")
    viewer = SalesFixtures.actor_for(tenant, "viewer", apps: [app])

    # current week: 10 first downloads + 4 re-downloads (US) + 2 EUR in-app units per day, one EUR refund, one USD sale
    download_series(tenant, source, app, @week_from, @week_to, 10)
    download_series(tenant, source, app, @week_from, @week_to, 4, %{kind: "redownload", country_code: "US"})
    sales_series(tenant, source, app, @week_from, @week_to, 2, price: "1.00")

    insert_daily(tenant, source, app, [
      %{
        report_date: ~D[2026-10-28],
        country_code: "AT",
        kind: "iap",
        units: -1,
        refund_units: 1,
        transactions: 1,
        proceeds_currency: "EUR",
        proceeds: Decimal.new("-1.00"),
        refund_proceeds: Decimal.new("1.00"),
        customer_total: Decimal.new("-1.40")
      },
      %{
        report_date: ~D[2026-10-29],
        kind: "iap",
        units: 3,
        transactions: 3,
        proceeds_currency: "USD",
        platform: "macos",
        country_code: "US",
        proceeds: Decimal.new("1.50"),
        customer_total: Decimal.new("2.10")
      }
    ])

    # previous week: 5 first downloads per day, nothing else
    download_series(tenant, source, app, ~D[2026-10-19], ~D[2026-10-25], 5)

    %{tenant: tenant, app: app, other: other, source: source, admin: admin, viewer: viewer}
  end

  # Money rounded to cents as plain strings (the database returns four decimals).
  defp m(money), do: money |> MetriOwl.Sales.Money.round_to(2) |> MetriOwl.Sales.Money.to_json()

  defp week_filters(extra \\ %{}),
    do: filters(Map.merge(%{from: @week_from, to: @week_to, compare: :previous_period}, extra))

  describe "overview" do
    test "sums downloads, units sold, refunds and money per currency (hand-computed)", %{admin: admin} do
      %{kpis: kpis} = Metrics.overview(admin, week_filters(), @opts)
      current = kpis.current

      assert current.first_downloads == 70
      assert current.redownloads == 28
      assert current.downloads == 98
      assert current.updates == 0
      # 7 days x 2 EUR units - 1 refunded + 3 USD units
      assert current.units_sold == 16
      assert current.refund_units == 1
      assert current.transactions == 18
      assert m(current.proceeds) == %{"EUR" => "13.00", "USD" => "1.50"}
      assert m(current.refund_proceeds) == %{"EUR" => "1.00"}
      assert m(current.revenue)["EUR"] == "18.20"
      # impressions are unknown (no analytics rows), not zero
      assert current.impressions == nil
    end

    test "compares with the previous period and computes the change", %{admin: admin} do
      result = Metrics.overview(admin, week_filters(), @opts)

      assert result.previous_range == {~D[2026-10-19], ~D[2026-10-25]}
      assert result.kpis.previous.downloads == 35
      assert result.kpis.delta.downloads == %{abs: 63, pct: 1.8}
      # no money in the previous week: the period has rows, so it is an empty map, not nil
      assert result.kpis.previous.proceeds == %{}
      assert result.kpis.delta.proceeds == %{"EUR" => %{abs: nil, pct: nil}, "USD" => %{abs: nil, pct: nil}}
      assert result.currencies == ["EUR", "USD"]
    end

    test "previous year without data gives nil previous figures and no delta", %{admin: admin} do
      result = Metrics.overview(admin, week_filters(%{compare: :previous_year}), @opts)

      assert result.kpis.previous.downloads == nil
      assert result.kpis.delta == nil
      assert result.kpis.current.downloads == 98
    end

    test "currency filter keeps counts but restricts money", %{admin: admin} do
      %{kpis: %{current: current}} = Metrics.overview(admin, week_filters(%{currency: "USD"}), @opts)

      assert current.units_sold == 16
      assert m(current.proceeds) == %{"USD" => "1.50"}
    end

    test "country and platform filters restrict the rows", %{admin: admin} do
      %{kpis: %{current: us}} = Metrics.overview(admin, week_filters(%{country: "US"}), @opts)
      assert us.downloads == 28
      assert us.first_downloads == 0
      assert us.units_sold == 3

      %{kpis: %{current: mac}} = Metrics.overview(admin, week_filters(%{platform: "macos"}), @opts)
      assert mac.units_sold == 3
      assert mac.downloads == 0
    end

    test "buckets are clipped to the range and flagged partial", %{admin: admin} do
      filters = week_filters(%{from: ~D[2026-10-28], to: ~D[2026-11-03], granularity: :week, compare: :none})
      %{series: series} = Metrics.overview(admin, filters, @opts)

      assert [first, second] = series
      assert {first.date, first.period_end, first.days, first.partial} == {~D[2026-10-28], ~D[2026-11-01], 5, true}
      assert {second.date, second.period_end, second.days, second.partial} == {~D[2026-11-02], ~D[2026-11-03], 2, true}
      # Oct 28 .. Nov 1: 5 days x 10 downloads; Nov 2 and 3 have no rows but were imported: a real zero
      assert first.first_downloads == 50
      assert second.first_downloads == 0
      assert first.complete and second.complete
    end

    test "days without any import are missing: the bucket is incomplete, days without rows are not zero" do
      tenant = TestTenants.b()
      admin = SalesFixtures.actor_for(tenant, "admin")
      app = app_fixture(tenant, %{name: "Gamma"})
      source = SalesFixtures.source_fixture(tenant, %{status: "ok"})
      download_series(tenant, source, app, ~D[2026-10-26], ~D[2026-10-27], 7)
      download_series(tenant, source, app, ~D[2026-10-30], ~D[2026-10-30], 9)

      filters =
        week_filters(%{app_ids: [app.id], compare: :none, granularity: :day, from: ~D[2026-10-26], to: ~D[2026-10-31]})

      %{series: series, availability: availability} = Metrics.overview(admin, filters, @opts)
      by_date = Map.new(series, &{&1.date, &1})

      assert by_date[~D[2026-10-26]].first_downloads == 7
      assert by_date[~D[2026-10-28]].first_downloads == nil
      refute by_date[~D[2026-10-28]].complete
      assert by_date[~D[2026-10-30]].first_downloads == 9
      assert availability.status == :partial
      assert availability.data_through == ~D[2026-10-30]
      assert ~D[2026-10-28] in availability.missing_days
      assert availability.note.en =~ "2 days"
    end

    test "an app without rows has nil figures and an empty availability", %{admin: admin, other: other} do
      result = Metrics.overview(admin, week_filters(%{app_ids: [other.id]}), @opts)

      assert result.kpis.current.downloads == nil
      assert result.kpis.current.proceeds == nil
      assert result.kpis.delta == nil
      assert Enum.all?(result.series, &(&1.downloads == nil))
      assert result.availability.status == :empty
    end

    test "without any source the availability says no_source", %{tenant: tenant} do
      other_tenant_actor = SalesFixtures.actor_for(TestTenants.b(), "admin")
      result = Metrics.overview(other_tenant_actor, week_filters(), @opts)
      assert result.availability.status == :no_source
      assert result.kpis.current.downloads == nil
      assert tenant.id != TestTenants.b().id
    end
  end

  describe "availability" do
    test "is stale when the data ends more than two days before yesterday" do
      tenant = TestTenants.b()
      admin = SalesFixtures.actor_for(tenant, "admin")
      app = app_fixture(tenant)
      source = SalesFixtures.source_fixture(tenant, %{status: "ok", sales_synced_through: ~D[2026-10-20]})
      download_series(tenant, source, app, ~D[2026-10-10], ~D[2026-10-20], 5)

      availability = Metrics.availability(admin, filters(%{app_ids: [app.id]}), @opts)

      assert availability.status == :stale
      assert availability.data_through == ~D[2026-10-20]
      assert availability.note.en =~ "2026-10-20"
      assert availability.note.de =~ "bis 20.10.2026"
    end

    test "is ok when the source is current and the range is covered", %{admin: admin} do
      availability = Metrics.availability(admin, week_filters(), @opts)
      assert availability.status == :ok
      assert availability.data_through == ~D[2026-11-03]
      assert availability.measures.sales
      refute availability.measures.analytics
    end

    test "a backfilling source marks the result as partial", %{source: source, admin: admin, tenant: tenant} do
      source |> Ash.Changeset.for_update(:update, %{status: "backfilling"}) |> Ash.update!(SalesFixtures.sys(tenant))
      availability = Metrics.availability(admin, week_filters(), @opts)

      assert availability.status == :partial
      assert availability.note.en =~ "history"
    end
  end

  describe "breakdowns" do
    test "by_country sorts by downloads and computes the share", %{admin: admin} do
      assert [de, us, at] = Metrics.by_country(admin, week_filters(), @opts)

      assert de.country == "DE"
      assert de.downloads == 70
      assert us.country == "US"
      assert us.downloads == 28
      assert_in_delta de.share_of_downloads, 70 / 98, 1.0e-9
      assert us.units_sold == 3
      assert {at.country, at.downloads, at.units_sold, at.refund_units} == {"AT", 0, -1, 1}
      assert de.impressions == nil
    end

    test "by_platform splits ios and macos", %{admin: admin} do
      rows = Metrics.by_platform(admin, week_filters(), @opts)
      assert Enum.map(rows, & &1.platform) == ["ios", "macos"]
      assert Enum.find(rows, &(&1.platform == "macos")).units_sold == 3
    end

    test "by_country fills impressions from the analytics territory", %{
      tenant: tenant,
      app: app,
      source: source,
      admin: admin
    } do
      insert_engagement(tenant, source, app, [
        {@week_from, "impression", 1000, "DE"},
        {@week_from, "page_view", 100, "DE"}
      ])

      rows = Metrics.by_country(admin, week_filters(), @opts)
      assert Enum.find(rows, &(&1.country == "DE")).impressions == 1000
      assert Enum.find(rows, &(&1.country == "US")).impressions == nil
    end

    test "by_product uses the facts", %{tenant: tenant, app: app, source: source, admin: admin} do
      SalesFixtures.product_fixture(tenant, source, app, %{sku: "COINS", kind: "iap", parent_sku: "APP1"})

      SalesFixtures.fact_fixture(tenant, source, app, %{
        report_date: @week_from,
        sku: "COINS",
        title: "Coins",
        product_kind: "iap",
        units: 3,
        proceeds_total: Decimal.new("2.10"),
        customer_total: Decimal.new("3.00"),
        proceeds_currency: "EUR"
      })

      SalesFixtures.fact_fixture(tenant, source, app, %{
        report_date: @week_from,
        sku: "COINS",
        title: "Coins",
        product_kind: "iap",
        units: -1,
        proceeds_total: Decimal.new("-0.70"),
        customer_total: Decimal.new("-1.00"),
        proceeds_currency: "EUR"
      })

      assert [row] = Metrics.by_product(admin, week_filters(), @opts)
      assert row.sku == "COINS"
      assert row.kind == "iap"
      assert row.parent_sku == "APP1"
      assert row.units_sold == 2
      assert row.refund_units == 1
      assert row.transactions == 2
      assert m(row.proceeds) == %{"EUR" => "1.40"}
      assert m(row.refund_proceeds) == %{"EUR" => "0.70"}
      assert row.app.name == "Alpha"
    end

    test "apps_overview lists apps without data with nil figures", %{admin: admin} do
      assert [alpha, beta] = Metrics.apps_overview(admin, week_filters(), @opts)

      assert alpha.app.name == "Alpha"
      assert alpha.kpis.downloads == 98
      assert alpha.delta.downloads.pct == 1.8
      assert alpha.sparkline == List.duplicate(14, 7)
      assert beta.kpis.downloads == nil
      assert beta.sparkline == List.duplicate(nil, 7)
      assert beta.availability.status == :empty
    end
  end

  describe "funnel" do
    test "computes labelled ratios from the analytics counts and never a rate without a denominator", %{
      tenant: tenant,
      app: app,
      source: source,
      admin: admin
    } do
      insert_engagement(tenant, source, app, [
        {@week_from, "impression", 1000},
        {@week_from, "page_view", 200},
        {@week_from, "first_time_download", 50},
        {@week_from, "redownload", 10},
        {~D[2026-10-27], "impression", 500},
        {~D[2026-10-27], "page_view", 100},
        {~D[2026-10-27], "first_time_download", 25},
        {@week_to, "impression", 1}
      ])

      funnel = Metrics.funnel(admin, week_filters(), @opts)

      assert funnel.impressions == 1501
      assert funnel.page_views == 300
      assert funnel.first_downloads == 75
      assert funnel.redownloads == 10
      assert funnel.downloads == 85
      assert_in_delta funnel.conversion.view_rate, 300 / 1501, 1.0e-9
      assert_in_delta funnel.conversion.download_rate, 0.25, 1.0e-9
      assert funnel.conversion.formulas.view_rate.en =~ "divided by impressions"
      assert funnel.conversion.note.en =~ "do not equal the conversion rate"
      assert [%{country: "DE"}] = funnel.by_country
      assert funnel.availability.status == :ok
    end

    test "without analytics rows everything is nil and the availability explains it", %{admin: admin} do
      funnel = Metrics.funnel(admin, week_filters(), @opts)

      assert funnel.impressions == nil
      assert funnel.conversion.view_rate == nil
      assert funnel.availability.status == :empty
      assert funnel.availability.note.en =~ ~r/analytics/i
    end

    test "a platform filter yields no analytics figures instead of wrong ones", %{
      tenant: tenant,
      app: app,
      source: source,
      admin: admin
    } do
      insert_engagement(tenant, source, app, [{@week_from, "impression", 1000}])
      assert Metrics.funnel(admin, week_filters(%{platform: "ios"}), @opts).impressions == nil
    end
  end

  describe "subscriptions" do
    test "sums events and reports the latest state", %{tenant: tenant, app: app, source: source, admin: admin} do
      SalesFixtures.subscription_event_fixture(tenant, source, app, %{
        event_date: @week_from,
        event: "Renew",
        quantity: 4
      })

      SalesFixtures.subscription_event_fixture(tenant, source, app, %{
        event_date: @week_from,
        event: "Cancel",
        quantity: 1
      })

      SalesFixtures.subscription_event_fixture(tenant, source, app, %{
        event_date: ~D[2026-10-27],
        event: "Renew",
        quantity: 2
      })

      import_id = SalesFixtures.import_fixture(tenant, source, %{kind: "subscription_state"}).id

      MetriOwl.Fixtures.create!(tenant, MetriOwl.Sales.SalesSubscriptionState, %{
        source_id: source.id,
        import_id: import_id,
        app_id: app.id,
        report_date: @week_to,
        subscription_apple_id: "S1",
        country_code: "DE",
        active_standard: 40,
        active_intro: 5,
        subscribers: 45,
        row_key: "state-1"
      })

      result = Metrics.subscriptions(admin, week_filters(), @opts)

      assert result.events.totals == %{"Renew" => 6, "Cancel" => 1}
      assert result.states.as_of == @week_to
      assert result.states.active_standard == 40
      assert result.states.subscribers == 45
      assert result.availability.status == :ok
    end

    test "Apple subscription reports are not shown under the Google Play filter", %{
      tenant: tenant,
      app: app,
      source: source,
      admin: admin
    } do
      SalesFixtures.subscription_event_fixture(tenant, source, app, %{event_date: @week_from, quantity: 4})
      import_id = SalesFixtures.import_fixture(tenant, source, %{kind: "subscription_state"}).id

      MetriOwl.Fixtures.create!(tenant, MetriOwl.Sales.SalesSubscriptionState, %{
        source_id: source.id,
        import_id: import_id,
        app_id: app.id,
        report_date: @week_to,
        subscription_apple_id: "S1",
        country_code: "DE",
        subscribers: 45,
        row_key: "state-gp"
      })

      assert Metrics.subscriptions(admin, week_filters(), @opts).events.totals != %{}

      for extra <- [%{store: "google_play"}, %{platform: "android"}] do
        result = Metrics.subscriptions(admin, week_filters(extra), @opts)
        assert result.events.totals == %{}, inspect(extra)
        assert result.states.subscribers == nil
        assert result.availability.status == :empty
        assert result.availability.measures.subscriptions == false
      end
    end

    test "no subscription rows: empty totals, nil states", %{admin: admin} do
      result = Metrics.subscriptions(admin, week_filters(), @opts)
      assert result.events.totals == %{}
      assert result.states.subscribers == nil
      assert result.availability.status == :empty
    end
  end

  describe "payouts" do
    test "financial actors see fiscal months, the consolidated region wins", %{
      tenant: tenant,
      app: app,
      source: source,
      admin: admin
    } do
      SalesFixtures.finance_line_fixture(tenant, source, app, %{
        fiscal_month: "2026-10",
        region_code: "ZZ",
        quantity: 10
      })

      SalesFixtures.finance_line_fixture(tenant, source, app, %{fiscal_month: "2026-10", region_code: "EU", quantity: 4})

      SalesFixtures.finance_line_fixture(tenant, source, app, %{
        fiscal_month: "2026-10",
        region_code: "ZZ",
        sale_or_return: "R",
        quantity: -1,
        extended_partner_share: Decimal.new("-0.70")
      })

      assert {:ok, %{months: [oct, sep]}} =
               Metrics.payouts(admin, filters(%{from: ~D[2026-09-01], to: ~D[2026-10-31]}), @opts)

      assert oct.fiscal_month == "2026-10"
      assert oct.report_available
      assert oct.regions == ["ZZ"]
      assert oct.quantity == 9
      assert m(oct.earnings) == %{"EUR" => "6.30"}
      assert m(oct.returns) == %{"EUR" => "-0.70"}
      refute sep.report_available
      assert sep.earnings == nil
    end

    test "lines without an app stay apart per product instead of sharing one title", %{
      admin: admin,
      tenant: tenant,
      source: source,
      app: app
    } do
      month = %{fiscal_month: "2026-10", region_code: "ZZ"}

      for {ref, sku, title, quantity} <- [
            {app, "a", "Pulse Report", 1},
            {app, "a.pro", "Pro", 2},
            {nil, "x.monthly", "Monatlich", 3},
            {nil, "x.yearly", "Jährlich", 4}
          ] do
        attrs = Map.merge(month, %{sku: sku, title: title, quantity: quantity})
        SalesFixtures.finance_line_fixture(tenant, source, ref, attrs)
      end

      assert {:ok, %{months: [oct]}} =
               Metrics.payouts(admin, filters(%{from: ~D[2026-10-01], to: ~D[2026-10-31]}), @opts)

      # The app line sums its products and is named after the app, not after one of the report titles.
      assert [%{quantity: 3, title: title, app: %{name: title}}] = Enum.filter(oct.by_app, & &1.app)
      assert title == app.name
      refute title in ["Pulse Report", "Pro"]

      assert oct.by_app |> Enum.reject(& &1.app) |> Enum.map(&{&1.title, &1.quantity}) ==
               [{"Jährlich", 4}, {"Monatlich", 3}]
    end

    test "non-financial and restricted actors get :forbidden", %{viewer: viewer, tenant: tenant, app: app} do
      assert {:error, :forbidden} = Metrics.payouts(viewer, filters(), @opts)

      restricted_financial = SalesFixtures.actor_for(tenant, "editor", apps: [app])

      MetriOwl.SalesFixtures.grant_financial_fixture(
        tenant,
        MetriOwl.Accounts.User |> Ash.get!(restricted_financial.user_id, SalesFixtures.sys(tenant))
      )

      granted =
        MetriOwl.Auth.Access.actor_for_user(
          tenant,
          Ash.get!(MetriOwl.Accounts.User, restricted_financial.user_id, SalesFixtures.sys(tenant))
        )

      assert {:error, :forbidden} = Metrics.payouts(granted, filters(), @opts)
    end
  end

  describe "permissions" do
    test "a non-financial viewer never sees money keys, anywhere", %{viewer: viewer} do
      result = Metrics.overview(viewer, week_filters(), @opts)
      refute Map.has_key?(result.kpis.current, :proceeds)
      refute Map.has_key?(result.kpis.current, :revenue)
      refute Map.has_key?(result.kpis.current, :refund_proceeds)
      refute Map.has_key?(result.kpis.previous, :proceeds)
      refute Map.has_key?(result.kpis.delta, :proceeds)
      assert Enum.all?(result.series, &(not Map.has_key?(&1, :proceeds)))
      assert result.currencies == []
      assert result.kpis.current.units_sold == 16

      for row <- Metrics.by_country(viewer, week_filters(), @opts) ++ Metrics.by_platform(viewer, week_filters(), @opts),
          do: refute(Map.has_key?(row, :proceeds))

      for row <- Metrics.apps_overview(viewer, week_filters(), @opts), do: refute(Map.has_key?(row.kpis, :proceeds))
    end

    test "a restricted viewer only sees the own apps, even when asking for others", %{
      tenant: tenant,
      viewer: viewer,
      other: other,
      source: source
    } do
      download_series(tenant, source, other, @week_from, @week_to, 100)

      all = Metrics.overview(viewer, week_filters(%{app_ids: [other.id]}), @opts)
      assert all.kpis.current.downloads == nil

      assert [only] = Metrics.apps_overview(viewer, week_filters(), @opts)
      assert only.app.name == "Alpha"

      own = Metrics.overview(viewer, week_filters(), @opts)
      assert own.kpis.current.first_downloads == 70
    end

    test "an actor of another tenant never reads data of this tenant", %{app: app} do
      b_admin = SalesFixtures.actor_for(TestTenants.b(), "admin")
      result = Metrics.overview(b_admin, week_filters(%{app_ids: [app.id]}), @opts)
      assert result.kpis.current.downloads == nil
      assert Metrics.by_country(b_admin, week_filters(%{app_ids: [app.id]}), @opts) == []
    end

    test "a restricted actor without any app gets empty results", %{tenant: tenant} do
      nobody = SalesFixtures.actor_for(tenant, "viewer", apps: [])
      result = Metrics.overview(nobody, week_filters(), @opts)
      assert result.kpis.current.downloads == nil
      assert result.series == []
      assert Metrics.apps_overview(nobody, week_filters(), @opts) == []
    end
  end

  describe "comparison with a single store whose newest day is not imported yet" do
    test "the change is computed over the imported days, so a missing last day is no drop" do
      tenant = TestTenants.b()
      app = app_fixture(tenant, %{name: "Solo", apple_id: "333"})
      source = source!(tenant, %{sales_synced_through: ~D[2026-11-02]})
      # previous period (Sep 5 - Oct 4) and the current one (Oct 5 - Nov 3): 10 a day, Nov 3 not reported yet
      download_series(tenant, source, app, ~D[2026-09-05], ~D[2026-11-02], 10)
      admin = SalesFixtures.actor_for(tenant, "admin")

      %{kpis: kpis, comparison: comparison} =
        Metrics.overview(admin, filters(%{compare: :previous_period}), today: ~D[2026-11-04])

      assert kpis.current.downloads == 290
      assert comparison.through == ~D[2026-11-02]
      assert kpis.delta.downloads.pct == 0.0
    end

    test "a fully imported single store keeps the plain change and names no day" do
      tenant = TestTenants.b()
      app = app_fixture(tenant, %{name: "Solo", apple_id: "333"})
      source = source!(tenant)
      download_series(tenant, source, app, ~D[2026-09-05], ~D[2026-11-03], 10)
      admin = SalesFixtures.actor_for(tenant, "admin")

      %{kpis: kpis, comparison: comparison} =
        Metrics.overview(admin, filters(%{compare: :previous_period}), today: ~D[2026-11-04])

      assert comparison.through == nil
      assert kpis.delta.downloads.pct == 0.0
    end
  end
end
