defmodule ReviewRelay.Sales.ReleaseImpactTest do
  use ReviewRelay.DataCase

  import ReviewRelay.SalesIntelFixtures

  alias ReviewRelay.Sales.ReleaseImpact
  alias ReviewRelay.{SalesFixtures, TestTenants}

  @opts [today: ~D[2026-11-04]]
  @release_day ~D[2026-10-15]

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant, %{name: "Pulse"})
    source = source!(tenant)
    admin = SalesFixtures.actor_for(tenant, "admin")
    viewer = SalesFixtures.actor_for(tenant, "viewer", apps: [app])
    %{tenant: tenant, app: app, source: source, admin: admin, viewer: viewer}
  end

  defp seed(ctx, before, aft, spike \\ 1000) do
    download_series(ctx.tenant, ctx.source, ctx.app, ~D[2026-09-01], Date.add(@release_day, -1), before)
    download_series(ctx.tenant, ctx.source, ctx.app, @release_day, @release_day, spike)
    download_series(ctx.tenant, ctx.source, ctx.app, Date.add(@release_day, 1), ~D[2026-11-03], aft)
  end

  defp codes(impact), do: Enum.map(impact.caveats, & &1.code)

  describe "windows" do
    test "compares 14 days before and after, the release day itself belongs to neither", ctx do
      seed(ctx, 100, 150)
      release!(ctx.tenant, ctx.app, "3.0", @release_day)

      assert [impact] = ReleaseImpact.compare(ctx.admin, ctx.app.id, @opts)

      assert impact.window_days == 14
      assert impact.release.version == "3.0"
      assert impact.release_day == @release_day
      assert impact.ranges.before == {~D[2026-10-01], ~D[2026-10-14]}
      assert impact.ranges.after == {~D[2026-10-16], ~D[2026-10-29]}
      assert impact.before.downloads == 1400
      assert impact.after.downloads == 2100
      assert impact.delta.downloads == %{abs: 700, pct: 0.5}
      assert impact.confidence == :high
      assert impact.z > 3.5
    end

    test "the window is a whole number of weeks between 7 and 28 days", ctx do
      seed(ctx, 100, 150)
      release!(ctx.tenant, ctx.app, "3.0", @release_day)

      assert [%{window_days: 7, before: %{downloads: 700}}] =
               ReleaseImpact.compare(ctx.admin, ctx.app.id, [window_days: 8] ++ @opts)

      assert [%{window_days: 28}] = ReleaseImpact.compare(ctx.admin, ctx.app.id, [window_days: 100] ++ @opts)
      assert ReleaseImpact.window_days(nil) == 14
      assert ReleaseImpact.window_days(21) == 21
    end

    test "carries the standing caveats and none about missing data when the windows are complete", ctx do
      seed(ctx, 100, 150)
      release!(ctx.tenant, ctx.app, "3.0", @release_day)
      [impact] = ReleaseImpact.compare(ctx.admin, ctx.app.id, @opts)

      assert "rollout_unknown" in codes(impact)
      assert "seasonality" in codes(impact)
      assert "no_analytics" in codes(impact)
      refute "window_not_complete" in codes(impact)
      refute "no_data" in codes(impact)
      refute "overlapping_release" in codes(impact)
      assert Enum.all?(impact.caveats, &(&1.de != "" and &1.en != ""))
    end
  end

  describe "data quality" do
    test "an after-window that is not over yet is flagged and has low confidence", ctx do
      late = ~D[2026-10-28]
      download_series(ctx.tenant, ctx.source, ctx.app, ~D[2026-09-01], ~D[2026-11-03], 100)
      release!(ctx.tenant, ctx.app, "3.1", late)

      assert [impact] = ReleaseImpact.compare(ctx.admin, ctx.app.id, @opts)
      assert "window_not_complete" in codes(impact)
      assert impact.confidence == :low
    end

    test "another release in the windows is an overlap and lowers the confidence", ctx do
      seed(ctx, 100, 150)
      release!(ctx.tenant, ctx.app, "3.0", @release_day)
      release!(ctx.tenant, ctx.app, "3.0.1", ~D[2026-10-20])

      impacts = ReleaseImpact.compare(ctx.admin, ctx.app.id, @opts)
      assert [newer, older] = impacts
      assert newer.release.version == "3.0.1"
      assert "overlapping_release" in codes(older)
      assert older.confidence == :medium
    end

    test "small volumes are flagged and never get a high confidence", ctx do
      seed(ctx, 5, 8, 6)
      release!(ctx.tenant, ctx.app, "3.0", @release_day)
      [impact] = ReleaseImpact.compare(ctx.admin, ctx.app.id, @opts)
      assert "low_volume" in codes(impact)
      assert impact.confidence == :low
    end

    test "a short baseline (history starts shortly before the release) is flagged", %{tenant: _} do
      tenant = TestTenants.b()
      app = app_fixture(tenant)

      source =
        SalesFixtures.source_fixture(tenant, %{
          status: "ok",
          sales_synced_through: ~D[2026-11-03],
          history_from: ~D[2026-10-10]
        })

      download_series(tenant, source, app, ~D[2026-10-10], ~D[2026-11-03], 100)
      release!(tenant, app, "1.0", @release_day)
      admin = SalesFixtures.actor_for(tenant, "admin")

      [impact] = ReleaseImpact.compare(admin, app.id, @opts)
      assert "short_baseline" in codes(impact)
      assert "incomplete_days" in codes(impact)
      assert impact.confidence != :high
    end

    test "no sales data at all: nil figures, no_data caveat, low confidence", %{tenant: tenant} = ctx do
      empty = app_fixture(tenant)
      release!(tenant, empty, "1.0", @release_day)
      [impact] = ReleaseImpact.compare(ctx.admin, empty.id, @opts)

      assert impact.before.downloads == nil
      assert impact.delta == nil
      assert "no_data" in codes(impact)
      assert impact.confidence == :low
    end

    test "releases of other stores have no sales figures but review statistics", ctx do
      seed(ctx, 100, 150)
      release!(ctx.tenant, ctx.app, "9.0", @release_day, %{source: "google_play", platform: "ANDROID"})
      review!(ctx.tenant, ctx.app, ~D[2026-10-10], 5, %{source: "google_play", external_review_id: "g1"})
      review!(ctx.tenant, ctx.app, ~D[2026-10-20], 1, %{source: "google_play", external_review_id: "g2"})

      [impact] = ReleaseImpact.compare(ctx.admin, ctx.app.id, @opts)
      assert impact.before.downloads == nil
      assert "no_data" in codes(impact)
      assert impact.reviews.before == %{count: 1, avg_rating: 5.0, negative: 0}
      assert impact.reviews.after == %{count: 1, avg_rating: 1.0, negative: 1}
    end

    test "review statistics before and after for App Store releases; nil without any review", ctx do
      seed(ctx, 100, 150)
      release!(ctx.tenant, ctx.app, "3.0", @release_day)
      [without] = ReleaseImpact.compare(ctx.admin, ctx.app.id, @opts)
      assert without.reviews.before == %{count: nil, avg_rating: nil, negative: nil}

      reviews!(ctx.tenant, ctx.app, [{~D[2026-10-05], 5}, {~D[2026-10-06], 3}, {~D[2026-10-20], 1}, {~D[2026-10-21], 2}])

      [impact] = ReleaseImpact.compare(ctx.admin, ctx.app.id, @opts)
      assert impact.reviews.before == %{count: 2, avg_rating: 4.0, negative: 0}
      assert impact.reviews.after == %{count: 2, avg_rating: 1.5, negative: 2}
    end
  end

  describe "access" do
    test "money only for financial actors, nothing for inaccessible or unknown apps",
         %{tenant: tenant, app: app, source: source} = ctx do
      seed(ctx, 100, 150)
      sales_series(tenant, source, app, ~D[2026-10-01], ~D[2026-10-29], 2, price: "2.00")
      release!(tenant, app, "3.0", @release_day)

      [admin_impact] = ReleaseImpact.compare(ctx.admin, app.id, @opts)
      [viewer_impact] = ReleaseImpact.compare(ctx.viewer, app.id, @opts)

      assert Map.has_key?(admin_impact.before, :proceeds)
      assert Decimal.equal?(admin_impact.after.proceeds["EUR"], Decimal.new("56"))
      refute Map.has_key?(viewer_impact.before, :proceeds)
      refute Map.has_key?(viewer_impact.delta, :proceeds)
      assert viewer_impact.after.units_sold == 28

      other = app_fixture(tenant)
      restricted = SalesFixtures.actor_for(tenant, "viewer", apps: [other])
      assert ReleaseImpact.compare(restricted, app.id, @opts) == []
      assert ReleaseImpact.compare(ctx.admin, "unknown", @opts) == []

      b_admin = SalesFixtures.actor_for(TestTenants.b(), "admin")
      assert ReleaseImpact.compare(b_admin, app.id, @opts) == []
    end
  end

  describe "effect_z/2" do
    test "weekly rhythm does not inflate the noise, a real shift is large, no data is nil" do
      rhythm = fn base -> for day <- 1..14, do: if(rem(day, 7) in [0, 6], do: base / 2, else: base) end
      z = ReleaseImpact.effect_z(rhythm.(100), rhythm.(130))
      assert z > 3.5
      assert ReleaseImpact.effect_z(rhythm.(100), rhythm.(100)) == 0.0
      assert ReleaseImpact.effect_z([nil, nil], [1, 2]) == nil
    end
  end
end
