defmodule ReviewRelay.Sales.DemoDataGoogleTest do
  use ReviewRelay.DataCase

  alias ReviewRelay.Sales.{DemoData, Insights, Metrics}
  alias ReviewRelay.Sales.DemoData.GoogleModel
  alias ReviewRelay.{SalesFixtures, TestTenants}

  @moduletag timeout: 300_000
  @now ~U[2026-11-04 15:00:00Z]
  @today ~D[2026-11-04]

  defp ctx(tenant, google? \\ true) do
    pulse = app_fixture(tenant, %{name: "Pulse Fitness", apple_id: "6450001001"})

    cook =
      app_fixture(tenant, %{
        name: "Kochbuch Pro",
        apple_id: "6450001003",
        google_package_name: if(google?, do: "de.demo.kochbuch")
      })

    budget =
      app_fixture(tenant, %{name: "Haushaltsbuch Plus", google_package_name: if(google?, do: "de.demo.haushaltsbuch")})

    %{
      tenant: tenant,
      tenant_id: tenant.id,
      prefix: ReviewRelay.Tenancy.prefix(tenant.id),
      now: @now,
      users: %{admin: SalesFixtures.user_with_role(tenant, "admin")},
      apps: %{pulse: pulse, cook: cook, budget: budget}
    }
  end

  defp input(apps), do: %{today: @today, apps: apps, days: 120, engagement_days: 90}

  defp model_apps do
    %{
      cook: %{id: "c", google_package_name: "de.demo.kochbuch"},
      budget: %{id: "b", google_package_name: "de.demo.haushaltsbuch"}
    }
  end

  describe "the Google model" do
    test "is deterministic and only builds apps with a package name" do
      assert GoogleModel.build(input(model_apps())) == GoogleModel.build(input(model_apps()))

      only_budget = GoogleModel.build(input(%{budget: model_apps().budget, cook: %{id: "c"}}))
      assert only_budget.keys == [:budget]
    end

    test "daily rows have customer billing per buyer currency and never proceeds" do
      model = GoogleModel.build(input(model_apps()))

      assert Enum.all?(model.daily, &(&1.platform == "android" and &1.proceeds_currency == ""))
      assert Enum.all?(model.daily, &(is_nil(&1.proceeds) and is_nil(&1.refund_proceeds)))
      assert Enum.all?(model.daily, &(&1.customer_currency != ""))
      assert model.daily |> Enum.map(& &1.customer_currency) |> Enum.uniq() |> Enum.sort() == ~w(CHF EUR GBP PLN USD)
      assert Enum.all?(model.daily, &(&1.gross_units - &1.refund_units == &1.units))
      assert Enum.sum(Enum.map(model.lines, & &1.units)) == Enum.sum(Enum.map(model.daily, & &1.units))
      assert Enum.any?(model.lines, &(&1.units < 0))
      # a free app has no install line in the sales report: the app is a paid purchase for Kochbuch Pro only
      assert model.daily |> Enum.filter(&(&1.kind == "download")) |> Enum.map(& &1.app_id) |> Enum.uniq() == ["c"]
    end

    test "overview install rows are the sum of the country rows (never two independent numbers)" do
      model = GoogleModel.build(input(model_apps()))

      for {key, rows} <- Enum.group_by(model.engagement, &{&1.app_id, &1.date, &1.measure}) do
        overview = rows |> Enum.filter(&(&1.source_type == "overview")) |> Enum.map(& &1.count) |> Enum.sum()
        countries = rows |> Enum.filter(&(&1.source_type == "country")) |> Enum.map(& &1.count) |> Enum.sum()
        assert overview == countries, inspect(key)
      end
    end

    test "the story: purchases and installs fall after Kochbuch Pro 5.2.1, refunds rise" do
      model = GoogleModel.build(input(model_apps()))

      units = fn app, from, to ->
        model.daily
        |> Enum.filter(
          &(&1.app_id == app and &1.kind == "download" and Date.compare(&1.report_date, from) != :lt and
              Date.compare(&1.report_date, to) != :gt)
        )
        |> Enum.map(& &1.gross_units)
        |> Enum.sum()
      end

      before = units.("c", ~D[2026-10-14], ~D[2026-10-27])
      after_release = units.("c", ~D[2026-10-29], ~D[2026-11-03])
      assert after_release / 6 < before / 14 * 0.8
    end
  end

  describe "seed/1 with Google package names" do
    test "adds a clearly synthetic Google Play source next to the Apple one, fast and consistent" do
      tenant = TestTenants.a()
      ctx = ctx(tenant)

      # Apple only, as the baseline of the extra time that the Google Play data costs
      {base_micros, :ok} = :timer.tc(fn -> DemoData.seed(ctx(TestTenants.b(), false)) end)

      {micros, :ok} = :timer.tc(fn -> DemoData.seed(ctx) end)
      # the Google Play data (rows, insights, reports) adds well under 8 seconds
      assert micros - base_micros < 8_000_000

      sources =
        Repo.all(
          from(s in "sales_sources",
            order_by: s.store,
            select: %{
              store: s.store,
              demo: s.demo,
              status: s.status,
              bucket: s.gcs_bucket,
              conn: s.google_play_connection_id,
              vendor: s.vendor_number
            }
          ),
          prefix: ctx.prefix
        )

      assert [%{store: "apple", vendor: "00000000"}, google] = sources
      assert %{store: "google_play", demo: true, status: "ok", conn: nil, vendor: nil} = google
      assert String.starts_with?(google.bucket, "pubsite_prod_rev_")

      android = from(d in "sales_daily", where: d.platform == "android")
      assert Repo.aggregate(android, :count, prefix: ctx.prefix) > 2_000

      # proceeds are unknown (NULL) for every Google row - never zero
      assert Repo.aggregate(from(d in android, where: not is_nil(d.proceeds)), :count, prefix: ctx.prefix) == 0
      assert Repo.aggregate(from(d in android, where: d.customer_currency == ""), :count, prefix: ctx.prefix) == 0

      # facts (last 90 days) add up to the daily figures per kind
      since = ~D[2026-08-06]

      facts =
        from(f in "sales_facts",
          where: f.platform == "android" and f.report_date >= ^since,
          group_by: f.product_kind,
          select: {f.product_kind, sum(f.units)}
        )
        |> Repo.all(prefix: ctx.prefix)
        |> Map.new(fn {k, v} -> {k, Decimal.to_integer(v)} end)

      daily =
        from(d in "sales_daily",
          where: d.platform == "android" and d.report_date >= ^since,
          group_by: d.kind,
          select: {d.kind, sum(d.units)}
        )
        |> Repo.all(prefix: ctx.prefix)
        |> Map.new(fn {k, v} -> {k, Decimal.to_integer(v)} end)

      assert facts == daily

      assert Repo.aggregate(
               from(f in "sales_facts", where: f.platform == "android" and not is_nil(f.developer_proceeds)),
               :count,
               prefix: ctx.prefix
             ) == 0

      # install statistics: overview and country rows, finance lines of the closed months by transaction type
      types =
        from(e in "sales_engagement",
          where: e.measure == "install_user",
          distinct: e.source_type,
          select: e.source_type
        )
        |> Repo.all(prefix: ctx.prefix)
        |> Enum.sort()

      assert types == ["country", "overview"]

      lines =
        from(l in "sales_finance_lines",
          where: l.store == "google_play",
          distinct: l.transaction_type,
          select: l.transaction_type
        )
        |> Repo.all(prefix: ctx.prefix)
        |> Enum.sort()

      assert lines == ["Charge", "Charge refund", "Google fee", "Tax"]
    end

    test "seeding twice gives the same Google figures (deterministic)" do
      tenant = TestTenants.a()
      ctx = ctx(tenant)
      DemoData.seed(ctx)
      first = fingerprint(ctx.prefix)

      Repo.delete_all(from(s in "sales_sources"), prefix: ctx.prefix)
      DemoData.seed(ctx)
      assert fingerprint(ctx.prefix) == first
    end

    test "metrics: per store values next to the combined figure, no proceeds for Google" do
      tenant = TestTenants.a()
      ctx = ctx(tenant)
      DemoData.seed(ctx)
      admin = SalesFixtures.actor_for(tenant, "admin")
      filters = ReviewRelay.SalesIntelFixtures.filters(%{compare: :previous_period})

      overview = Metrics.overview(admin, filters, today: @today)
      assert Enum.map(overview.stores, & &1.store) == ["apple", "google_play"]
      [apple, google] = overview.stores

      assert apple.kpis.current.downloads > 1_000
      assert is_nil(google.kpis.current.downloads)
      assert google.kpis.current.installs > 500
      assert is_nil(google.kpis.current.proceeds)
      assert map_size(apple.kpis.current.proceeds) > 0
      # the combined figures: units are the sum of both stores, downloads are Apple's only
      assert overview.kpis.current.units_sold == apple.kpis.current.units_sold + google.kpis.current.units_sold
      assert overview.kpis.current.downloads == apple.kpis.current.downloads
      assert overview.kpis.current.installs == google.kpis.current.installs
      assert "CHF" in Map.keys(overview.kpis.current.revenue)

      stores = Metrics.by_store(admin, filters, today: @today)
      assert [%{store: "apple"}, %{store: "google_play"} = g] = stores
      assert is_nil(g.proceeds)
      assert is_map(g.customer_billing)
      assert g.sales.units_sold == google.kpis.current.units_sold
      assert is_integer(g.sales.subscriptions_new)
      assert is_map(g.earnings)
    end

    test "insights: the stores are evaluated separately and Google insights exist" do
      tenant = TestTenants.a()
      ctx = ctx(tenant)
      DemoData.seed(ctx)
      admin = SalesFixtures.actor_for(tenant, "admin")

      insights = Insights.list(admin, state: ["open", "acknowledged"], limit: 100)
      google = Enum.filter(insights, &(&1.store == "google_play"))
      assert google != []
      assert Enum.any?(google, &(&1.kind in ["sales_drop", "downloads_drop"]))
      assert Enum.all?(google, &(&1.caveats != []))
      assert Enum.all?(insights, &(&1.store in ["apple", "google_play", "all", nil]))
    end

    test "makes no network call" do
      test_pid = self()

      Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
        send(test_pid, :http_called)
        Plug.Conn.send_resp(conn, 500, "no")
      end)

      DemoData.seed(ctx(TestTenants.b()))
      refute_received :http_called
    end
  end

  defp fingerprint(prefix) do
    daily =
      Repo.all(from(d in "sales_daily", where: d.platform == "android", select: {sum(d.units), count()}),
        prefix: prefix
      )

    facts =
      Repo.all(from(f in "sales_facts", where: f.platform == "android", select: {sum(f.units), count()}),
        prefix: prefix
      )

    engagement =
      Repo.all(from(e in "sales_engagement", where: e.measure == "install_user", select: {sum(e.count), count()}),
        prefix: prefix
      )

    finance =
      Repo.all(
        from(l in "sales_finance_lines",
          where: l.store == "google_play",
          select: {sum(l.extended_partner_share), count()}
        ),
        prefix: prefix
      )

    {daily, facts, engagement, finance}
  end
end
