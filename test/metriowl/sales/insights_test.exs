defmodule MetriOwl.Sales.InsightsTest do
  use MetriOwl.DataCase

  import MetriOwl.SalesIntelFixtures

  require Ash.Query

  alias MetriOwl.Sales.{Insights, SalesInsight}
  alias MetriOwl.{SalesFixtures, TestTenants}

  doctest MetriOwl.Sales.Insights
  doctest MetriOwl.Sales.InsightRules
  doctest MetriOwl.Sales.InsightText
  doctest MetriOwl.Sales.ReleaseImpact

  # as_of is Tuesday 2026-11-03 (yesterday); the observation window is Oct 28 .. Nov 3
  @today ~D[2026-11-04]
  @as_of ~D[2026-11-03]
  @obs_from ~D[2026-10-28]
  @series_from ~D[2026-08-20]

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant, %{name: "Pulse"})
    source = source!(tenant)
    admin = SalesFixtures.actor_for(tenant, "admin")
    viewer = SalesFixtures.actor_for(tenant, "viewer", apps: [app])
    %{tenant: tenant, app: app, source: source, admin: admin, viewer: viewer}
  end

  # weekday level 120, weekend 60, small deterministic jitter; `factor` applies from `@obs_from` on
  defp downloads(date, factor, level \\ 120) do
    weekend = Date.day_of_week(date) in [6, 7]
    base = if weekend, do: level / 2, else: level
    jitter = rem(Date.to_gregorian_days(date) * 7919, 9) - 4
    scale = if Date.compare(date, @obs_from) != :lt, do: factor, else: 1.0
    round(base * scale + jitter)
  end

  defp seed_downloads(%{tenant: tenant, app: app, source: source}, factor \\ 1.0, level \\ 120) do
    download_series(tenant, source, app, @series_from, @as_of, &downloads(&1, factor, level))
  end

  defp run(tenant, opts \\ []), do: Insights.run_tenant(tenant.id, Keyword.merge([today: @today], opts))
  defp list(actor, opts \\ []), do: Insights.list(actor, opts)

  describe "detection rules" do
    test "a steady series with a strong weekly rhythm produces no insight", ctx do
      seed_downloads(ctx)
      run(ctx.tenant)
      assert list(ctx.admin) == []
    end

    test "a drop of the last 7 days is detected, with evidence, caveats and a deterministic key", ctx do
      seed_downloads(ctx, 0.4)
      run(ctx.tenant)

      assert [insight] = list(ctx.admin)
      assert insight.kind == "downloads_drop"
      assert insight.metric == "downloads"
      assert insight.app_name == "Pulse"
      assert insight.severity == "critical"
      assert insight.confidence == "high"
      assert insight.state == "open"
      refute insight.financial
      assert {insight.period_start, insight.period_end} == {@obs_from, @as_of}
      assert_in_delta insight.change_pct, -0.6, 0.03
      assert insight.baseline_value > insight.observed_value
      assert insight.insight_key == "downloads_drop|#{ctx.app.id}|downloads||2026-11-02"
      assert Enum.any?(insight.caveats, &(&1.code == "correlation"))
      assert insight.evidence["params"]["window_days"] == 7
      assert length(insight.evidence["series"]) == 7
    end

    test "a single release next to the drop is context (caveat, version), two releases lower the confidence", ctx do
      seed_downloads(ctx, 0.4)
      release!(ctx.tenant, ctx.app, "2.0", ~D[2026-10-29])
      run(ctx.tenant)

      assert [one] = list(ctx.admin)
      assert one.release_version == "2.0"
      assert one.confidence == "high"
      assert "overlapping_release" in Enum.map(one.caveats, & &1.code)
      assert Insights.summary(one, "de") =~ "Release 2.0"

      release!(ctx.tenant, ctx.app, "2.0.1", ~D[2026-10-31])
      run(ctx.tenant)
      assert [two] = list(ctx.admin)
      assert two.confidence == "medium"
    end

    test "re-running upserts instead of duplicating and keeps acknowledged state", ctx do
      seed_downloads(ctx, 0.4)
      run(ctx.tenant)
      [first] = list(ctx.admin)
      assert {:ok, %{state: "acknowledged"}} = Insights.acknowledge(ctx.admin, first.id)

      run(ctx.tenant)
      run(ctx.tenant)

      assert [again] = list(ctx.admin, state: ["open", "acknowledged"])
      assert again.id == first.id
      assert again.state == "acknowledged"
      assert Insights.count(ctx.admin, state: ["open", "acknowledged", "resolved"]) == 1
    end

    test "an insight that no longer holds is resolved, and reopened if it holds again", ctx do
      seed_downloads(ctx, 0.4)
      run(ctx.tenant)
      assert [%{id: id}] = list(ctx.admin)

      normal = Enum.map(Date.range(@obs_from, @as_of), &{&1, downloads(&1, 1.0)})

      for {date, value} <- normal do
        Repo.update_all(
          from(d in "sales_daily", where: d.report_date == ^date),
          [set: [units: value, gross_units: value]],
          prefix: MetriOwl.Tenancy.prefix(ctx.tenant.id)
        )
      end

      run(ctx.tenant)
      assert list(ctx.admin) == []
      assert {:ok, %{state: "resolved"}} = Insights.get(ctx.admin, id)

      for {date, value} <- normal do
        Repo.update_all(
          from(d in "sales_daily", where: d.report_date == ^date),
          [set: [units: div(value, 3), gross_units: div(value, 3)]],
          prefix: MetriOwl.Tenancy.prefix(ctx.tenant.id)
        )
      end

      run(ctx.tenant)
      assert [%{id: ^id, state: "open"}] = list(ctx.admin)
    end

    test "a surge is detected as downloads_surge", ctx do
      seed_downloads(ctx, 2.0)
      run(ctx.tenant)
      assert [%{kind: "downloads_surge", change_pct: change}] = list(ctx.admin)
      assert_in_delta change, 1.0, 0.05
    end

    test "small baselines are suppressed (low sample size)", ctx do
      seed_downloads(ctx, 0.3, 12)
      run(ctx.tenant)
      assert list(ctx.admin) == []
    end

    test "a short history is not evaluated", %{tenant: tenant, app: app, source: source, admin: admin} do
      download_series(tenant, source, app, ~D[2026-10-20], @as_of, &downloads(&1, 0.3))
      run(tenant)
      assert list(admin) == []
    end

    test "nothing is detected while a source is backfilling", %{tenant: tenant, source: source, admin: admin} = ctx do
      seed_downloads(ctx, 0.4)
      source |> Ash.Changeset.for_update(:update, %{status: "backfilling"}) |> Ash.update!(SalesFixtures.sys(tenant))
      run(tenant)
      assert list(admin) == []
    end

    test "stale data produces and resolves nothing", %{tenant: tenant, admin: admin} = ctx do
      seed_downloads(ctx, 0.4)
      run(tenant)
      assert [%{state: "open"}] = list(admin)

      run(tenant, today: ~D[2026-11-12])
      assert [%{state: "open"}] = list(admin)
    end

    test "a day without imported data inside the window means no evaluation, not a zero",
         %{tenant: tenant, source: source, admin: admin} = ctx do
      seed_downloads(ctx, 0.4)

      source
      |> Ash.Changeset.for_update(:update, %{sales_synced_through: nil, history_from: nil})
      |> Ash.update!(SalesFixtures.sys(tenant))

      Repo.delete_all(from(d in "sales_daily", where: d.report_date == ^~D[2026-10-30]),
        prefix: MetriOwl.Tenancy.prefix(tenant.id)
      )

      run(tenant)
      assert list(admin) == []
    end

    test "financial insights (proceeds) are flagged and hidden from non-financial actors",
         %{tenant: tenant, app: app, source: source} = ctx do
      level = fn date ->
        weekend = Date.day_of_week(date) in [6, 7]
        base = if weekend, do: 12, else: 24
        if Date.compare(date, @obs_from) != :lt, do: div(base, 3), else: base
      end

      sales_series(tenant, source, app, @series_from, @as_of, level, price: "2.00", currency: "EUR")
      run(tenant)

      all = list(ctx.admin)
      assert proceeds = Enum.find(all, &(&1.metric == "proceeds"))
      assert proceeds.financial
      assert proceeds.currency == "EUR"
      assert %Decimal{} = proceeds.observed_value
      assert proceeds.kind == "sales_drop"
      assert units = Enum.find(all, &(&1.metric == "units_sold"))
      refute units.financial

      visible = list(ctx.viewer)
      assert Enum.map(visible, & &1.metric) == ["units_sold"]
      assert Insights.count(ctx.viewer) == 1
      assert Insights.count(ctx.admin) == 2
      assert {:error, _} = Insights.get(ctx.viewer, proceeds.id)
    end

    test "rating drop after a release", %{tenant: tenant, app: app} = ctx do
      seed_downloads(ctx)
      release!(tenant, app, "2.0", ~D[2026-10-10])

      before =
        for d <- Date.range(~D[2026-09-28], ~D[2026-10-09]),
            do: {d, if(rem(Date.day_of_week(d), 2) == 0, do: 5, else: 4)}

      after_ =
        for d <- Date.range(~D[2026-10-11], ~D[2026-10-24]),
            do: {d, if(rem(Date.day_of_week(d), 2) == 0, do: 2, else: 1)}

      reviews!(tenant, app, before ++ after_)

      run(tenant)

      assert insight = Enum.find(list(ctx.admin), &(&1.kind == "rating_drop_after_release"))
      assert insight.release_version == "2.0"
      assert insight.metric == "avg_rating"
      assert insight.observed_value < insight.baseline_value
      assert insight.evidence["params"]["n_after"] >= 5
      assert insight.insight_key == "rating_drop_after_release|#{app.id}|2.0|app_store"
    end

    test "no rating insight for too few reviews", %{tenant: tenant, app: app} = ctx do
      seed_downloads(ctx)
      release!(tenant, app, "2.0", ~D[2026-10-10])
      reviews!(tenant, app, [{~D[2026-10-05], 5}, {~D[2026-10-12], 1}, {~D[2026-10-13], 1}])
      run(tenant)
      assert Enum.filter(list(ctx.admin), &(&1.kind == "rating_drop_after_release")) == []
    end

    test "release effect on downloads with confidence and caveats", %{tenant: tenant, app: app} = ctx do
      release_day = ~D[2026-10-05]
      release!(tenant, app, "3.0", release_day)

      download_series(tenant, ctx.source, app, @series_from, @as_of, fn date ->
        downloads(date, 1.0, if(Date.compare(date, release_day) == :gt, do: 180, else: 120))
      end)

      run(tenant)

      assert insight = Enum.find(list(ctx.admin), &(&1.kind == "release_effect"))
      assert insight.release_version == "3.0"
      assert_in_delta insight.change_pct, 0.5, 0.06
      assert insight.confidence in ["medium", "high"]
      codes = Enum.map(insight.caveats, & &1.code)
      assert "rollout_unknown" in codes and "seasonality" in codes and "correlation" in codes
      assert insight.evidence["release"]["version"] == "3.0"
    end

    test "conversion decline from the analytics counts", %{tenant: tenant, app: app, source: source} = ctx do
      seed_downloads(ctx)

      rows =
        for date <- Date.range(~D[2026-09-30], @as_of), measure <- ["page_view", "first_time_download"] do
          recent? = Date.compare(date, @obs_from) != :lt
          page_views = 1000
          downloads = if recent?, do: 60, else: 120
          {date, measure, if(measure == "page_view", do: page_views, else: downloads)}
        end

      insert_engagement(tenant, source, app, rows)
      run(tenant)

      assert insight = Enum.find(list(ctx.admin), &(&1.kind == "conversion_decline"))
      assert insight.metric == "download_rate"
      assert_in_delta insight.observed_value, 0.06, 0.001
      assert_in_delta insight.baseline_value, 0.12, 0.001
      assert "analytics_counts" in Enum.map(insight.caveats, & &1.code)
    end

    test "negative reviews up while sales fall", %{tenant: tenant, app: app} = ctx do
      seed_downloads(ctx, 0.6)
      older = for week <- 1..4, do: {Date.add(@obs_from, -7 * week + 2), 2}
      recent = for day <- 0..5, do: {Date.add(@obs_from, day), 1}
      reviews!(tenant, app, older ++ recent ++ [{~D[2026-10-01], 5}, {~D[2026-10-02], 5}])
      run(tenant)

      kinds = Enum.map(list(ctx.admin), & &1.kind)
      assert "negative_reviews_sales_down" in kinds
      assert "downloads_drop" in kinds
    end
  end

  describe "texts" do
    test "titles and summaries exist in both languages and never claim a cause", ctx do
      seed_downloads(ctx, 0.4)
      run(ctx.tenant)
      [insight] = list(ctx.admin)

      assert Insights.title(insight, "de") == "Downloads deutlich gesunken"
      assert Insights.title(insight, :en) == "Downloads dropped noticeably"
      de = Insights.summary(insight, "de")
      en = Insights.summary(insight, "en")
      assert de =~ "wochentagsbereinigten"
      assert en =~ "weekday-adjusted"
      assert de =~ "keine Ursachenanalyse"
      assert %{de: _, en: _} = Insights.text(insight, :summary)
      refute String.downcase(en) =~ "caused by"
    end
  end

  describe "sync failures" do
    test "are recorded per source, upserted, visible without figures, and cleared", ctx do
      source_id = ctx.source.id
      Insights.report_sync_failure(ctx.tenant.id, source_id, "Zugriff verweigert (403)")
      Insights.report_sync_failure(ctx.tenant.id, source_id, "Zugriff verweigert (403)")

      assert [failure] = list(ctx.viewer)
      assert failure.kind == "sync_failure"
      assert failure.app_id == nil
      assert failure.insight_key == "sync_failure|#{source_id}"
      assert Insights.summary(failure, "de") =~ "Zugriff verweigert"
      assert Insights.title(failure, "en") == "Sales data import disturbed"

      Insights.clear_sync_failure(ctx.tenant.id, source_id)
      assert list(ctx.admin) == []

      Insights.report_sync_failure(ctx.tenant.id, source_id, "again")
      assert [%{state: "open"}] = list(ctx.admin)
    end

    test "an open failure keeps the day it started; a new episode starts today", ctx do
      source_id = ctx.source.id
      key = "sync_failure|#{source_id}"
      today = MetriOwl.Sales.Filters.pacific_today()
      started = Date.add(today, -3)
      sys = MetriOwl.Tenancy.system_opts(ctx.tenant.id)
      read = fn -> SalesInsight |> Ash.Query.filter(insight_key == ^key) |> Ash.read_one!(sys) end

      Insights.report_sync_failure(ctx.tenant.id, source_id, "invalid_report: broken")
      read.() |> Ash.Changeset.for_update(:update, %{period_start: started}, sys) |> Ash.update!(sys)

      Insights.report_sync_failure(ctx.tenant.id, source_id, "invalid_report: broken")
      assert %{period_start: ^started, period_end: ^today} = read.()

      Insights.clear_sync_failure(ctx.tenant.id, source_id)
      Insights.report_sync_failure(ctx.tenant.id, source_id, "invalid_report: broken")
      assert %{state: "open", period_start: ^today} = read.()
    end
  end

  describe "access" do
    test "acknowledge and resolve need editor rights and are audited", ctx do
      insight = SalesFixtures.insight_fixture(ctx.tenant, ctx.app)

      assert {:error, %MetriOwl.UserError{}} = Insights.acknowledge(ctx.viewer, insight.id)

      editor = SalesFixtures.actor_for(ctx.tenant, "editor")
      assert {:ok, %{state: "acknowledged"}} = Insights.acknowledge(editor, insight.id)
      assert {:ok, %{state: "resolved", resolved_at: %DateTime{}}} = Insights.resolve(editor, insight.id)

      audited =
        Repo.all(from(a in "audit_logs", where: a.event == "sales.insight_resolved", select: a.entity_id),
          prefix: MetriOwl.Tenancy.prefix(ctx.tenant.id)
        )

      assert insight.id in audited
    end

    test "a restricted viewer only sees insights of the own apps; tenants are isolated", ctx do
      other = app_fixture(ctx.tenant)
      SalesFixtures.insight_fixture(ctx.tenant, ctx.app)
      hidden = SalesFixtures.insight_fixture(ctx.tenant, other)

      assert [_] = list(ctx.viewer)
      assert {:error, _} = Insights.get(ctx.viewer, hidden.id)
      assert length(list(ctx.admin)) == 2

      b_admin = SalesFixtures.actor_for(TestTenants.b(), "admin")
      assert list(b_admin) == []
      assert {:error, _} = Insights.get(b_admin, hidden.id)
    end

    test "filters: kind, state, minimum severity, since, limit", ctx do
      SalesFixtures.insight_fixture(ctx.tenant, ctx.app, %{
        kind: "sales_drop",
        severity: "critical",
        period_end: ~D[2026-10-01]
      })

      SalesFixtures.insight_fixture(ctx.tenant, ctx.app, %{
        kind: "downloads_drop",
        severity: "info",
        period_end: ~D[2026-10-20]
      })

      SalesFixtures.insight_fixture(ctx.tenant, ctx.app, %{kind: "downloads_surge", state: "resolved"})

      assert Insights.count(ctx.admin) == 2
      assert [%{kind: "sales_drop"}] = list(ctx.admin, kind: "sales_drop")
      assert [%{severity: "critical"}] = list(ctx.admin, severity: "critical")
      assert [%{kind: "downloads_drop"}] = list(ctx.admin, since: ~D[2026-10-10])
      assert [%{kind: "downloads_surge"}] = list(ctx.admin, state: "resolved")
      assert [%{kind: "downloads_drop"}] = list(ctx.admin, limit: 1)
    end
  end
end
