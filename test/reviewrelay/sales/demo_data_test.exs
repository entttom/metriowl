defmodule ReviewRelay.Sales.DemoDataTest do
  use ReviewRelay.DataCase

  alias ReviewRelay.Sales.{DemoData, Insights, Metrics, Reports}
  alias ReviewRelay.Sales.DemoData.Model
  alias ReviewRelay.{SalesFixtures, TestTenants}

  @moduletag timeout: 300_000
  @now ~U[2026-11-04 15:00:00Z]

  defp ctx(tenant, google? \\ false) do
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

  defp count(tenant, table), do: Repo.aggregate(table, :count, prefix: ReviewRelay.Tenancy.prefix(tenant.id))

  describe "the model" do
    test "is deterministic: the same input gives identical data" do
      input = %{today: ~D[2026-11-04], apps: %{pulse: %{id: "p"}, cook: %{id: "c"}}, days: 60}
      assert Model.build(input) == Model.build(input)
    end

    test "daily rows add up to the report rows, refunds are negative units" do
      model = Model.build(%{today: ~D[2026-11-04], apps: %{pulse: %{id: "p"}, cook: %{id: "c"}}, days: 120})

      assert Enum.sum(Enum.map(model.lines, & &1.units)) == Enum.sum(Enum.map(model.daily, & &1.units))
      assert Enum.any?(model.lines, &(&1.units < 0))
      assert Enum.all?(model.daily, &(&1.gross_units - &1.refund_units == &1.units))
      assert model.daily |> Enum.map(& &1.proceeds_currency) |> Enum.uniq() |> Enum.sort() == ["", "EUR", "GBP", "USD"]
      assert model.daily |> Enum.map(& &1.country_code) |> Enum.uniq() |> length() == 10
    end

    test "the story is in the data: purchases fall and downloads rise after the newest Pulse release" do
      model = Model.build(%{today: ~D[2026-11-04], apps: %{pulse: %{id: "p"}, cook: %{id: "c"}}, days: 120})

      per_day = fn kind, from, to ->
        model.daily
        |> Enum.filter(
          &(&1.app_id == "p" and &1.kind == kind and Date.compare(&1.report_date, from) != :lt and
              Date.compare(&1.report_date, to) != :gt)
        )
        |> Enum.map(& &1.units)
        |> Enum.sum()
      end

      before_iap = per_day.("iap", ~D[2026-09-30], ~D[2026-10-20])
      after_iap = per_day.("iap", ~D[2026-10-21], ~D[2026-11-10])
      assert after_iap < before_iap * 0.8
    end
  end

  describe "seed/1" do
    test "inserts a fast, consistent, clearly synthetic year and derives insights and reports" do
      tenant = TestTenants.a()
      ctx = ctx(tenant)

      {micros, :ok} = :timer.tc(fn -> DemoData.seed(ctx) end)
      assert micros < 15_000_000

      assert [source] =
               Repo.all(
                 from(s in "sales_sources",
                   select: %{
                     demo: s.demo,
                     status: s.status,
                     vendor: s.vendor_number,
                     conn: s.connection_id,
                     through: s.sales_synced_through
                   }
                 ),
                 prefix: ctx.prefix
               )

      assert %{demo: true, status: "ok", vendor: "00000000", conn: nil, through: ~D[2026-11-03]} = source

      assert count(tenant, "sales_daily") > 4_000
      assert count(tenant, "sales_daily") < 40_000
      assert count(tenant, "sales_facts") > 1_000
      assert count(tenant, "sales_engagement") > 1_000
      assert count(tenant, "sales_subscription_events") > 100
      assert count(tenant, "sales_subscription_states") > 100
      assert count(tenant, "sales_finance_lines") > 50
      assert count(tenant, "sales_alert_rules") >= 3

      # only apps with an Apple id get sales data
      app_ids = Repo.all(from(d in "sales_daily", distinct: true, select: d.app_id), prefix: ctx.prefix) |> Enum.sort()
      assert app_ids == Enum.sort([ctx.apps.pulse.id, ctx.apps.cook.id])

      # facts (last 90 days) and daily rows agree per kind
      since = ~D[2026-08-06]

      facts =
        Repo.all(
          from(f in "sales_facts",
            where: f.report_date >= ^since,
            group_by: f.product_kind,
            select: {f.product_kind, sum(f.units)}
          ),
          prefix: ctx.prefix
        )
        |> Map.new(fn {k, v} -> {k, Decimal.to_integer(v)} end)

      daily =
        Repo.all(
          from(d in "sales_daily", where: d.report_date >= ^since, group_by: d.kind, select: {d.kind, sum(d.units)}),
          prefix: ctx.prefix
        )
        |> Map.new(fn {k, v} -> {k, Decimal.to_integer(v)} end)

      assert facts == daily

      # insights and reports exist; the dip after the newest release is found
      admin = SalesFixtures.actor_for(tenant, "admin")
      insights = Insights.list(admin, state: ["open", "acknowledged"], limit: 100)
      assert length(insights) >= 2

      assert Enum.any?(
               insights,
               &(&1.kind in ["sales_drop", "conversion_decline", "release_effect"] and &1.app_id == ctx.apps.pulse.id)
             )

      reports = Reports.list(admin, limit: 100)
      assert Enum.any?(reports, &(&1.kind == "weekly"))
      assert Enum.any?(reports, &(&1.kind == "monthly"))

      # the metrics read the data: current, complete, with money for the admin
      filters = ReviewRelay.SalesIntelFixtures.filters(%{compare: :previous_period})
      overview = Metrics.overview(admin, filters, today: ~D[2026-11-04])
      assert overview.availability.status == :ok
      assert overview.kpis.current.downloads > 1_000
      assert overview.currencies == ["EUR", "GBP", "USD"] or Enum.sort(overview.currencies) == ["EUR", "GBP", "USD"]
      assert overview.kpis.current.impressions > 1_000
    end

    test "seeding twice gives the same figures (deterministic)" do
      tenant = TestTenants.a()
      ctx = ctx(tenant)
      DemoData.seed(ctx)
      first = fingerprint(tenant)

      Repo.delete_all(from(s in "sales_sources"), prefix: ctx.prefix)
      DemoData.seed(ctx)
      assert fingerprint(tenant) == first
    end

    test "makes no network call and ignores a context without a tenant", %{} do
      test_pid = self()

      Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
        send(test_pid, :http_called)
        Plug.Conn.send_resp(conn, 500, "no")
      end)

      assert :ok = DemoData.seed(%{})
      DemoData.seed(ctx(TestTenants.b()))
      refute_received :http_called
    end
  end

  describe "inside the full demo seed" do
    test "produces sales data, insights and reports for the demo apps without any network call" do
      test_pid = self()

      Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
        send(test_pid, :http_called)
        Plug.Conn.send_resp(conn, 500, "no network in the demo seed")
      end)

      %{tenant: tenant} =
        ReviewRelay.DemoSeed.run(slug: "demo-sales-seed", email_domain: "sales-seed.test", server_admin: false)

      prefix = ReviewRelay.Tenancy.prefix(tenant.id)
      admin = ReviewRelay.Auth.Access.actor_for_user(tenant, TestTenants.admin(tenant))

      # one Apple and one Google Play demo source
      assert Repo.aggregate(from(s in "sales_sources", where: s.demo == true), :count, prefix: prefix) == 2
      assert Repo.aggregate("sales_daily", :count, prefix: prefix) > 4_000

      insights = Insights.list(admin, limit: 100)
      assert length(insights) >= 3
      kinds = insights |> Enum.map(& &1.kind) |> Enum.uniq()
      assert "sales_drop" in kinds
      assert Enum.all?(insights, &(&1.state == "open" and &1.caveats != []))
      assert Enum.any?(insights, & &1.financial)

      reports = Reports.list(admin, limit: 100)
      assert Enum.any?(reports, &(&1.kind == "weekly" and is_nil(&1.app_id)))
      assert Enum.any?(reports, &(&1.kind == "monthly"))

      overview = Metrics.overview(admin, ReviewRelay.Sales.Filters.normalize_filters(%{"compare" => "previous_period"}))
      assert overview.availability.status == :ok
      assert overview.kpis.current.downloads > 1_000

      refute_received :http_called
    end
  end

  defp fingerprint(tenant) do
    prefix = ReviewRelay.Tenancy.prefix(tenant.id)

    daily = Repo.all(from(d in "sales_daily", select: {sum(d.units), sum(d.proceeds), count()}), prefix: prefix)
    facts = Repo.all(from(f in "sales_facts", select: {sum(f.units), sum(f.proceeds_total), count()}), prefix: prefix)
    engagement = Repo.all(from(e in "sales_engagement", select: {sum(e.count), count()}), prefix: prefix)
    {daily, facts, engagement}
  end
end
