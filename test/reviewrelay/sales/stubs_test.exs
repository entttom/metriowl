defmodule ReviewRelay.Sales.StubsTest do
  @moduledoc "The interface stubs return well-formed empty results (never invented numbers) and keep their signatures."
  use ExUnit.Case, async: true

  alias ReviewRelay.{ASO, Sales, UserError}
  alias ReviewRelay.Sales.{Availability, Kpis}

  doctest ReviewRelay.Sales.Export
  doctest ReviewRelay.Sales.Availability
  doctest ReviewRelay.ASO.Rules
  doctest ReviewRelay.ASO.Suggestions

  @actor %ReviewRelay.Actor{kind: :user, tenant_id: "t", user_id: "u", role: "viewer", app_ids: :all}
  @filters Sales.Filters.normalize_filters(%{}, today: ~D[2026-11-04])

  test "metrics are empty with no_source availability and no money keys for non-financial actors" do
    overview = Sales.Metrics.overview(@actor, @filters)
    assert overview.availability.status == :no_source
    assert overview.series == []
    assert overview.kpis.current == Kpis.empty(false)
    assert overview.kpis.previous == nil
    assert Sales.Metrics.by_country(@actor, @filters) == []
    assert Sales.Metrics.apps_overview(@actor, @filters) == []
    assert Sales.Metrics.funnel(@actor, @filters).conversion.view_rate == nil
    assert Sales.Metrics.subscriptions(@actor, @filters).states.subscribers == nil
    assert Sales.Metrics.availability(@actor, @filters).status == :no_source
    assert Sales.Metrics.payouts(@actor, @filters) == {:error, :forbidden}
  end

  test "combined series and release impact are empty" do
    assert %{buckets: [], availability: %{status: :no_source}} = Sales.Combined.series(@actor, @filters)
    assert Sales.ReleaseImpact.compare(@actor, "app", window_days: 14) == []
  end

  test "insights, reports, sources and alerts read as empty" do
    assert Sales.Insights.list(@actor) == []
    assert Sales.Insights.count(@actor) == 0
    assert Sales.Reports.list(@actor) == []
    assert Sales.Sources.list(@actor) == []
    assert Sales.Sources.status(@actor) == []
    assert Sales.Alerts.list_rules(@actor) == []
    assert :ok = Sales.Sync.run_tenant("t")
    assert :ok = Sales.Aggregates.rebuild("t", "s", [~D[2026-11-01]])
    assert :ok = Sales.Insights.run_tenant("t")
    assert :ok = Sales.Alerts.run_tenant("t")
    assert :ok = Sales.Reports.generate_due("t", ~U[2026-11-04 10:00:00Z])
    assert :ok = Sales.ReportDelivery.deliver_due("t")
    assert :ok = Sales.DemoData.seed(%{})
  end

  test "unimplemented mutations return a user error in both languages" do
    assert {:error, %UserError{de: de, en: en}} = Sales.Sources.connect(@actor, %{})
    assert de != "" and en != ""
    assert {:error, %UserError{}} = Sales.Insights.acknowledge(@actor, "x")
    assert {:error, %UserError{}} = Sales.AISummary.explain(@actor, {:insight, "x"})
    assert {:error, %UserError{}} = Sales.Alerts.save_rule(@actor, %{kind: "revenue_drop"})
  end

  test "export validates the kind and protects payouts; header only otherwise" do
    assert {:ok, [header], "sales-countries-2026-10-05_2026-11-03.csv"} =
             Sales.Export.csv_stream(@actor, "countries", @filters)

    line = IO.iodata_to_binary(header)
    assert String.starts_with?(line, "country,downloads,")
    refute line =~ "proceeds"
    assert {:error, %UserError{}} = Sales.Export.csv_stream(@actor, :payouts, @filters)
    assert {:error, %UserError{}} = Sales.Export.csv_stream(@actor, "nope", @filters)
  end

  test "csv cells are quoted and protected against formula injection" do
    row =
      Sales.Export.encode_row(["=cmd|' /C calc'!A0", "+1", "-1", "@x", "plain", "say \"hi\"", "a\nb", -1, nil])
      |> IO.iodata_to_binary()

    assert row == "'=cmd|' /C calc'!A0,'+1,'-1,'@x,plain,\"say \"\"hi\"\"\",\"a\nb\",-1,\r\n"
  end

  test "availability constructor is well formed" do
    availability = Availability.no_source()
    assert availability.status in Availability.statuses()
    refute Availability.has_data?(availability)
    assert availability.measures.finance == false
  end

  test "aso functions treat unknown apps like apps without data and the pure helpers work" do
    assert ASO.Listings.list(@actor, "app") == []
    assert ASO.Listings.history(@actor, "app", "apple", "de-DE") == []
    assert ASO.Analyses.latest(@actor, "app") == []
    assert {:error, %UserError{}} = ASO.Analyses.run(@actor, "app")
    assert {:error, %UserError{}} = ASO.KeywordIdeas.generate(@actor, "app")
    assert ASO.Suggestions.list(@actor, "app") == []
    assert {:ok, %{apps: 0, errors: []}} = ASO.MetadataSync.sync_tenant("t")
    assert %{score: nil, findings: []} = ASO.Rules.analyze(%{name: "x"})
    assert %{locales: [], limits: %{"apple" => %{"name" => %{max: 30}}}} = ASO.Localization.overview(@actor, "app")
    assert %{before_after: [], availability: %{status: :no_source}} = ASO.Conversion.report(@actor, "app", @filters)
    assert {:error, %UserError{}} = ASO.Suggestions.generate(@actor, "app", "apple", "de-DE", ["name"])
  end

  test "rules validate limits in characters and bytes" do
    assert ASO.Rules.validate_field("apple", "name", String.duplicate("ä", 30)) == []
    assert [%{id: "limit_exceeded"}] = ASO.Rules.validate_field("apple", "keywords", String.duplicate("ä", 51))
    assert ASO.Rules.validate_field("apple", "keywords", String.duplicate("a", 100)) == []
    assert ASO.Rules.validate_field("apple", "unknown_field", String.duplicate("a", 9999)) == []
    assert ASO.Rules.validate_field("google_play", "short_description", String.duplicate("a", 81)) != []
  end
end
