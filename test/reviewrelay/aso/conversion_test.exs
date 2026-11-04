defmodule ReviewRelay.ASO.ConversionTest do
  @moduledoc "Conversion report: equal-length windows, minimum sample, caveats, availability, by country, authorization."
  use ReviewRelay.DataCase, async: false

  alias ReviewRelay.ASO.{Conversion, Listings}
  alias ReviewRelay.ASOFakeMetrics
  alias ReviewRelay.Sales.Filters
  alias ReviewRelay.{SalesFixtures, TestTenants}

  @today ~D[2026-11-04]

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    editor = SalesFixtures.actor_for(tenant, "editor")
    filters = Filters.normalize_filters(%{"from" => "2026-09-20", "to" => "2026-11-03"}, today: @today)
    %{tenant: tenant, app: app, editor: editor, filters: filters}
  end

  defp snapshot(tenant, app, observed_on, fields, locale \\ "de-DE") do
    {:ok, _} =
      Listings.put(tenant.id, app.id, "apple", locale, fields,
        source: "api",
        observed_at: DateTime.new!(observed_on, ~T[10:00:00], "Etc/UTC")
      )
  end

  # a baseline on 2026-10-01 and a change observed on `day`
  defp with_change(tenant, app, day) do
    snapshot(tenant, app, ~D[2026-10-01], %{name: "Kochbuch Pro", subtitle: "Alt"})
    snapshot(tenant, app, day, %{name: "Kochbuch Pro", subtitle: "Neu"})
  end

  defp funnel(before_downloads, after_downloads, change_day, page_views \\ 120) do
    Process.put(:aso_funnel_daily, fn day ->
      index = rem(Date.day_of_year(day), 2)
      downloads = if Date.compare(day, change_day) == :gt, do: after_downloads, else: before_downloads
      %{impressions: 1000, page_views: page_views, first_downloads: downloads + index}
    end)
  end

  defp report(editor, app, filters, opts \\ []) do
    Conversion.report(editor, app.id, filters, [metrics: ASOFakeMetrics, today: @today] ++ opts)
  end

  test "compares equal-length windows before and after the observation day and drops the day itself", %{
    tenant: tenant,
    app: app,
    editor: editor,
    filters: filters
  } do
    with_change(tenant, app, ~D[2026-10-15])
    funnel(40, 10, ~D[2026-10-15])

    assert %{before_after: [entry]} = report(editor, app, filters)
    assert %{store: "apple", locale: "de-DE", changed_fields: ["subtitle"], window_days: 14} = entry

    # one call for the period, then before (10-01..10-14) and after (10-16..10-29)
    assert_received {:funnel_call, ~D[2026-09-20], ~D[2026-11-03]}
    assert_received {:funnel_call, ~D[2026-10-01], ~D[2026-10-14]}
    assert_received {:funnel_call, ~D[2026-10-16], ~D[2026-10-29]}

    assert entry.before.page_views == 14 * 120 and entry.after.page_views == 14 * 120
    assert entry.delta["download_rate"] < -0.5
    assert entry.delta["page_views"] == 0.0
    assert entry.confidence == :high
  end

  test "caveats: observed not published, correlation not causation, all countries; never causal wording", %{
    tenant: tenant,
    app: app,
    editor: editor,
    filters: filters
  } do
    with_change(tenant, app, ~D[2026-10-15])
    funnel(40, 10, ~D[2026-10-15])

    %{before_after: [entry]} = report(editor, app, filters)
    codes = Enum.map(entry.caveats, & &1.code)
    assert "observed_not_published" in codes and "correlation_not_causation" in codes and "all_countries" in codes
    refute "overlapping_changes" in codes

    texts = Enum.map_join(entry.caveats, " ", &(&1.de <> " " <> &1.en))
    assert texts =~ "Beobachtet, nicht zwingend zu diesem Zeitpunkt veröffentlicht"
    assert texts =~ "Observed, not necessarily published at this time"
    assert texts =~ "coincides with"
    refute texts =~ "caused by" or texts =~ "verursacht"

    country = report(editor, app, %{filters | country: "DE"}).before_after |> hd()
    refute "all_countries" in Enum.map(country.caveats, & &1.code)
  end

  test "an incomplete after window shortens both windows equally", %{
    tenant: tenant,
    app: app,
    editor: editor,
    filters: filters
  } do
    with_change(tenant, app, ~D[2026-10-28])
    funnel(40, 10, ~D[2026-10-28])

    assert %{before_after: [entry]} = report(editor, app, filters)
    assert entry.window_days == 6
    assert_received {:funnel_call, ~D[2026-10-22], ~D[2026-10-27]}
    assert_received {:funnel_call, ~D[2026-10-29], ~D[2026-11-03]}
    assert "incomplete_window" in Enum.map(entry.caveats, & &1.code)
    assert entry.delta
  end

  test "a change observed yesterday has no after window: no numbers, low confidence", %{
    tenant: tenant,
    app: app,
    editor: editor,
    filters: filters
  } do
    with_change(tenant, app, ~D[2026-11-03])
    funnel(40, 10, ~D[2026-11-03])

    assert %{before_after: [entry]} = report(editor, app, filters)
    assert entry.window_days == 0

    assert entry.before == %{
             impressions: nil,
             page_views: nil,
             first_downloads: nil,
             view_rate: nil,
             download_rate: nil
           }

    assert entry.after == entry.before and entry.delta == nil and entry.confidence == :low
    assert "incomplete_window" in Enum.map(entry.caveats, & &1.code)
  end

  test "too little data suppresses the delta and keeps the confidence low", %{
    tenant: tenant,
    app: app,
    editor: editor,
    filters: filters
  } do
    with_change(tenant, app, ~D[2026-10-15])
    funnel(1, 0, ~D[2026-10-15], 3)

    assert %{before_after: [entry]} = report(editor, app, filters)
    assert entry.delta == nil and entry.confidence == :low
    assert "small_sample" in Enum.map(entry.caveats, & &1.code)
    # the observed values stay visible
    assert entry.before.page_views == 14 * 3
  end

  test "other changes in the window lower the confidence", %{tenant: tenant, app: app, editor: editor, filters: filters} do
    with_change(tenant, app, ~D[2026-10-15])
    snapshot(tenant, app, ~D[2026-10-20], %{name: "Kochbuch Pro", subtitle: "Neu", keywords: "abc,def"}, "en-US")
    snapshot(tenant, app, ~D[2026-10-21], %{name: "Kochbuch Pro", subtitle: "Neu", keywords: "abc,def,ghi"}, "en-US")
    funnel(40, 10, ~D[2026-10-15])

    entries = report(editor, app, filters).before_after
    assert length(entries) == 2
    first = Enum.find(entries, &(&1.locale == "de-DE"))
    assert "overlapping_changes" in Enum.map(first.caveats, & &1.code)
    assert first.confidence in [:low, :medium]
  end

  test "baselines and changes outside the filter period are not reported", %{
    tenant: tenant,
    app: app,
    editor: editor,
    filters: filters
  } do
    with_change(tenant, app, ~D[2026-10-15])
    funnel(40, 10, ~D[2026-10-15])

    assert [%{changed_fields: ["subtitle"]}] = report(editor, app, filters).before_after
    narrow = Filters.normalize_filters(%{"from" => "2026-10-20", "to" => "2026-11-03"}, today: @today)
    assert report(editor, app, narrow).before_after == []
  end

  test "by country: the period table and the per-change comparison", %{
    tenant: tenant,
    app: app,
    editor: editor,
    filters: filters
  } do
    with_change(tenant, app, ~D[2026-10-15])
    funnel(40, 10, ~D[2026-10-15])

    Process.put(:aso_funnel_countries, fn from, _to ->
      downloads = if Date.compare(from, ~D[2026-10-15]) == :gt, do: 5, else: 20

      [
        %{
          country: "DE",
          impressions: 5000,
          page_views: 700,
          first_downloads: downloads,
          redownloads: 0,
          view_rate: 0.14,
          download_rate: downloads / 700
        }
      ]
    end)

    result = report(editor, app, filters)
    assert [%{country: "DE"}] = result.by_country
    assert [%{countries: [%{country: "DE", before: before, after: after_kpis, delta: delta}]}] = result.before_after
    assert before.first_downloads == 20 and after_kpis.first_downloads == 5
    assert delta["first_downloads"] == -0.75
  end

  test "without Analytics reports there are no numbers, only the explanation", %{
    tenant: tenant,
    app: app,
    editor: editor,
    filters: filters
  } do
    with_change(tenant, app, ~D[2026-10-15])

    result = Conversion.report(editor, app.id, filters, today: @today)
    assert result.availability.status in [:no_source, :empty, :stale]
    assert [entry] = result.before_after
    assert Enum.all?(Map.values(entry.before), &is_nil/1) and Enum.all?(Map.values(entry.after), &is_nil/1)
    assert entry.delta == nil and entry.confidence == :low
    assert "no_analytics" in Enum.map(entry.caveats, & &1.code)
  end

  test "no changes observed gives an empty list; inaccessible apps and other tenants get an empty report", %{
    tenant: tenant,
    app: app,
    editor: editor,
    filters: filters
  } do
    assert %{before_after: [], by_country: []} = report(editor, app, filters)

    with_change(tenant, app, ~D[2026-10-15])
    funnel(40, 10, ~D[2026-10-15])
    restricted = SalesFixtures.actor_for(tenant, "viewer", apps: [app_fixture(tenant)])
    foreign = SalesFixtures.actor_for(TestTenants.b(), "admin")

    for actor <- [restricted, foreign] do
      assert %{before_after: [], by_country: [], availability: %{status: :no_source}} = report(actor, app, filters)
    end

    viewer = SalesFixtures.actor_for(tenant, "viewer")
    assert [_] = report(viewer, app, filters).before_after
  end
end
