defmodule ReviewRelay.Sales.ReportsTest do
  use ReviewRelay.DataCase

  import ReviewRelay.SalesIntelFixtures

  alias ReviewRelay.Sales.Reports
  alias ReviewRelay.{SalesFixtures, TestTenants}

  @now ~U[2026-11-04 15:00:00Z]
  @series_from ~D[2026-09-01]
  @as_of ~D[2026-11-03]

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant, %{name: "Pulse"})
    other = app_fixture(tenant, %{name: "Beta"})
    source = source!(tenant)
    admin = SalesFixtures.actor_for(tenant, "admin")
    viewer = SalesFixtures.actor_for(tenant, "viewer", apps: [app])

    download_series(tenant, source, app, @series_from, @as_of, fn date ->
      if Date.day_of_week(date) in [6, 7], do: 60, else: 120
    end)

    sales_series(tenant, source, app, @series_from, @as_of, 3, price: "2.00")
    download_series(tenant, source, other, @series_from, @as_of, 10)

    release!(tenant, app, "2.0", ~D[2026-10-27])

    reviews!(tenant, app, [
      {~D[2026-10-21], 1},
      {~D[2026-10-22], 5},
      {~D[2026-10-23], 4},
      {~D[2026-10-24], 5},
      {~D[2026-10-25], 5}
    ])

    reviews!(tenant, app, [
      {~D[2026-10-28], 1},
      {~D[2026-10-28], 1},
      {~D[2026-10-29], 2},
      {~D[2026-10-30], 1},
      {~D[2026-10-31], 5},
      {~D[2026-11-01], 4}
    ])

    %{tenant: tenant, app: app, other: other, source: source, admin: admin, viewer: viewer}
  end

  defp generate(tenant, now \\ @now, opts \\ []), do: Reports.generate_due(tenant.id, now, opts)

  describe "generation" do
    test "creates the weekly reports of the last complete Monday to Sunday per app and for the workspace", ctx do
      generate(ctx.tenant)

      weekly = Reports.list(ctx.admin, kind: "weekly", limit: 50)
      current = Enum.filter(weekly, &(&1.period_start == ~D[2026-10-26]))
      assert Enum.all?(current, &(&1.period_end == ~D[2026-11-01]))
      assert current |> Enum.map(& &1.app_name) |> Enum.sort() == [nil, "Beta", "Pulse"]
      # the week before is generated as well (catch-up)
      assert Enum.any?(weekly, &(&1.period_start == ~D[2026-10-19]))
    end

    test "monthly reports are due after the 5th and cover the previous calendar month", ctx do
      generate(ctx.tenant, ~U[2026-11-06 15:00:00Z])
      monthly = Reports.list(ctx.admin, kind: "monthly")
      assert Enum.all?(monthly, &(&1.period_start == ~D[2026-10-01] and &1.period_end == ~D[2026-10-31]))
      assert length(monthly) == 3

      generate(ctx.tenant, ~U[2026-11-04 15:00:00Z])

      assert Reports.list(ctx.admin, kind: "monthly", limit: 50)
             |> Enum.map(& &1.period_start)
             |> Enum.uniq()
             |> Enum.sort() ==
               [~D[2026-09-01], ~D[2026-10-01]]
    end

    test "is idempotent: running again changes nothing", ctx do
      generate(ctx.tenant)
      first = Reports.list(ctx.admin, limit: 100)
      generate(ctx.tenant)
      generate(ctx.tenant)
      second = Reports.list(ctx.admin, limit: 100)

      assert Enum.map(first, & &1.id) |> Enum.sort() == Enum.map(second, & &1.id) |> Enum.sort()
      assert length(first) == length(Enum.uniq_by(first, &{&1.kind, &1.period_start, &1.app_id}))
    end

    test "no report while the period is incomplete or has no sales rows", %{tenant: tenant, source: source} = ctx do
      source
      |> Ash.Changeset.for_update(:update, %{sales_synced_through: nil, history_from: nil})
      |> Ash.update!(SalesFixtures.sys(tenant))

      Repo.delete_all(from(d in "sales_daily", where: d.report_date == ^~D[2026-10-29]),
        prefix: ReviewRelay.Tenancy.prefix(tenant.id)
      )

      generate(tenant)
      weekly = Reports.list(ctx.admin, kind: "weekly", limit: 50)
      refute Enum.any?(weekly, &(&1.period_start == ~D[2026-10-26]))
      assert Enum.any?(weekly, &(&1.period_start == ~D[2026-10-19]))
    end

    test "an app without any sales rows gets no report", %{tenant: tenant} = ctx do
      app = app_fixture(tenant, %{name: "Silent"})
      generate(tenant)
      refute Enum.any?(Reports.list(ctx.admin, limit: 100), &(&1.app_id == app.id))
    end

    test "a refreshed report keeps its id; a delivered one is never rewritten",
         %{tenant: tenant, app: app, source: source} = ctx do
      generate(tenant)
      [report] = Reports.list(ctx.admin, kind: "weekly", app_id: app.id, limit: 1)
      downloads = report.body.kpis.downloads

      insert_daily(tenant, source, app, [
        %{report_date: ~D[2026-10-27], country_code: "FR", kind: "download", units: 50}
      ])

      generate(tenant)
      assert [refreshed] = Reports.list(ctx.admin, kind: "weekly", app_id: app.id, limit: 1)
      assert refreshed.id == report.id
      assert refreshed.body.kpis.downloads == downloads + 50

      Reports.mark_delivered(tenant.id, report.id)

      insert_daily(tenant, source, app, [
        %{report_date: ~D[2026-10-27], country_code: "ES", kind: "download", units: 70}
      ])

      generate(tenant)
      assert {:ok, delivered} = Reports.get(ctx.admin, report.id)
      assert delivered.body.kpis.downloads == downloads + 50
      assert %DateTime{} = delivered.delivered_at
    end
  end

  describe "content" do
    setup ctx do
      generate(ctx.tenant)
      [report] = Reports.list(ctx.admin, kind: "weekly", app_id: ctx.app.id, limit: 1)
      {:ok, full} = Reports.get(ctx.admin, report.id)
      Map.put(ctx, :report, full)
    end

    test "sections: downloads, units, reviews with the change against the previous period", %{report: report} do
      body = report.body
      # 5 weekdays x 120 + 2 weekend days x 60
      assert body.kpis.downloads == 720
      assert body.previous.downloads == 720
      assert body.delta.downloads == %{abs: 0, pct: 0.0}
      assert body.kpis.units_sold == 21
      assert body.reviews.current == %{count: 6, avg_rating: 14 / 6, negative: 4}
      assert body.reviews.previous.negative == 1
      assert [%{country: "DE", downloads: 720}] = body.top_countries
      assert body.availability.status in [:ok, :partial, :stale]
      refute Map.has_key?(body.kpis, :proceeds)
    end

    test "summary has German and English text, no money, and no causal wording", %{report: report} do
      assert report.summary.de =~ "720 Downloads"
      assert report.summary.en =~ "720 downloads"
      assert report.summary_text == report.summary.de
      refute report.summary.de =~ "EUR"
      refute String.downcase(report.summary.en) =~ "caused by"
    end

    test "recommendations are rule based and never claim a cause", %{report: report} do
      assert rec = Enum.find(report.recommendations, &(&1.code == "negative_reviews_after_release"))
      assert rec.de =~ "Version 2.0"
      assert rec.de =~ "nicht belegt"
      assert rec.en =~ "not proven"
      assert rec.evidence["version"] == "2.0"
      assert rec.evidence["negative_current"] == 4
    end

    test "finance is present for financial actors only", %{report: report, viewer: viewer, tenant: tenant} do
      assert %{proceeds: %{"EUR" => proceeds}} = report.finance
      assert Decimal.equal?(proceeds, Decimal.new("42"))
      assert report.finance.summary.de =~ "EUR"

      assert {:ok, seen} = Reports.get(viewer, report.id)
      assert seen.finance == nil
      assert seen.body.kpis.downloads == 720

      granted = SalesFixtures.user_with_role(tenant, "viewer", apps: [])
      SalesFixtures.grant_financial_fixture(tenant, granted)
      assert Reports.list(viewer, kind: "weekly") |> Enum.all?(&is_nil(&1.finance))
    end
  end

  describe "access" do
    test "a restricted viewer only sees reports of the own apps, not workspace or other apps", ctx do
      generate(ctx.tenant)
      visible = Reports.list(ctx.viewer, limit: 100)
      assert visible != []
      assert Enum.all?(visible, &(&1.app_id == ctx.app.id))
      assert length(Reports.list(ctx.admin, limit: 100)) > length(visible)

      [workspace] =
        Reports.list(ctx.admin, kind: "weekly", limit: 100)
        |> Enum.filter(&(is_nil(&1.app_id) and &1.period_start == ~D[2026-10-26]))

      assert {:error, _} = Reports.get(ctx.viewer, workspace.id)
    end

    test "another tenant cannot read reports", ctx do
      generate(ctx.tenant)
      [report | _] = Reports.list(ctx.admin)
      b_admin = SalesFixtures.actor_for(TestTenants.b(), "admin")
      assert Reports.list(b_admin) == []
      assert {:error, _} = Reports.get(b_admin, report.id)
    end
  end

  describe "periods" do
    test "weekly periods end on the last Sunday and monthly ones follow the 5th rule" do
      assert [{"weekly", ~D[2026-10-26], ~D[2026-11-01]}, {"weekly", ~D[2026-10-19], ~D[2026-10-25]}] =
               Reports.weekly_periods(~D[2026-11-03], 2)

      assert [{"weekly", ~D[2026-10-26], ~D[2026-11-01]}] = Reports.weekly_periods(~D[2026-11-01], 1)
      assert [{"monthly", ~D[2026-10-01], ~D[2026-10-31]}] = Reports.monthly_periods(~D[2026-11-06], 1)
      assert [{"monthly", ~D[2026-09-01], ~D[2026-09-30]}] = Reports.monthly_periods(~D[2026-11-05], 1)
    end
  end
end
