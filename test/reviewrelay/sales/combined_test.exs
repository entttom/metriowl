defmodule ReviewRelay.Sales.CombinedTest do
  use ReviewRelay.DataCase

  import ReviewRelay.SalesIntelFixtures

  alias ReviewRelay.{Fixtures, SalesFixtures, TestTenants}
  alias ReviewRelay.Sales.Combined

  @opts [today: ~D[2026-11-04]]
  @from ~D[2026-10-26]
  @to ~D[2026-11-01]

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant, %{name: "Pulse"})
    source = source!(tenant)
    admin = SalesFixtures.actor_for(tenant, "admin")
    viewer = SalesFixtures.actor_for(tenant, "viewer", apps: [app])

    download_series(tenant, source, app, @from, @to, 10)
    sales_series(tenant, source, app, @from, @to, 2, price: "1.00")
    release!(tenant, app, "2.0", ~D[2026-10-28])
    reviews!(tenant, app, [{~D[2026-10-27], 2}, {~D[2026-10-28], 5}, {~D[2026-10-28], 1}, {~D[2026-11-01], 4}])

    Fixtures.create!(tenant, ReviewRelay.Intelligence.Incident, %{
      app_id: app.id,
      incident_key: "crash-2-0",
      title: "Absturz nach dem Update",
      app_version: "2.0",
      created_at: DateTime.new!(~D[2026-10-29], ~T[10:00:00], "Etc/UTC")
    })

    %{tenant: tenant, app: app, source: source, admin: admin, viewer: viewer}
  end

  defp series(actor, extra \\ %{}),
    do: Combined.series(actor, filters(Map.merge(%{from: @from, to: @to}, extra)), @opts)

  test "sales and reviews share the buckets; marker lists carry releases and incidents", %{admin: admin} do
    result = series(admin)
    by_date = Map.new(result.buckets, &{&1.date, &1})

    assert length(result.buckets) == 7

    assert by_date[~D[2026-10-27]] |> Map.take([:downloads, :review_count, :avg_rating, :negative_reviews]) ==
             %{downloads: 10, review_count: 1, avg_rating: 2.0, negative_reviews: 1}

    assert %{review_count: 2, avg_rating: 3.0, negative_reviews: 1} = by_date[~D[2026-10-28]]
    assert [%{version: "2.0", app_name: "Pulse"}] = by_date[~D[2026-10-28]].releases
    assert [%{title: "Absturz nach dem Update"}] = by_date[~D[2026-10-29]].incidents
    assert by_date[~D[2026-10-30]].review_count == 0
    assert by_date[~D[2026-10-30]].avg_rating == nil

    assert result.totals.downloads == 70
    assert result.totals.review_count == 4
    assert result.totals.negative_reviews == 2
    assert_in_delta result.totals.avg_rating, 3.0, 1.0e-9
    assert [%{version: "2.0"}] = result.releases
    assert [%{severity: "warning"}] = result.incidents
    assert result.review_availability.status == :ok
    assert result.availability.status == :ok
  end

  test "money (proceeds) per currency for financial actors only", %{admin: admin, viewer: viewer} do
    bucket = hd(series(admin).buckets)
    assert Decimal.equal?(bucket.proceeds["EUR"], Decimal.new("2"))
    assert Map.has_key?(series(admin).totals, :proceeds)

    result = series(viewer)
    assert Enum.all?(result.buckets, &(not Map.has_key?(&1, :proceeds)))
    refute Map.has_key?(result.totals, :proceeds)
  end

  test "the correlation caveat is part of the result, in both languages", %{admin: admin} do
    result = series(admin)
    assert result.note.en =~ "not evidence of a cause"
    assert result.caveat.de =~ "Korrelation ist keine Kausalität"
    assert result.caveat.en =~ "Correlation is not causation"
  end

  test "weekly buckets are clipped and flagged", %{admin: admin} do
    result = series(admin, %{from: ~D[2026-10-28], to: ~D[2026-11-03], granularity: :week})
    assert [first, second] = result.buckets
    assert {first.date, first.period_end, first.partial} == {~D[2026-10-28], ~D[2026-11-01], true}
    assert {second.date, second.period_end} == {~D[2026-11-02], ~D[2026-11-03]}
    assert first.review_count == 3
    assert first.downloads == 50
  end

  test "without any review the review figures are nil, not zero", %{tenant: tenant, source: source} do
    app = app_fixture(tenant, %{name: "Quiet"})
    download_series(tenant, source, app, @from, @to, 3)
    admin = SalesFixtures.actor_for(tenant, "admin")

    result = series(admin, %{app_ids: [app.id]})
    assert Enum.all?(result.buckets, &(&1.review_count == nil and &1.avg_rating == nil and &1.negative_reviews == nil))
    assert result.review_availability.status == :no_source
    assert result.totals.review_count == nil
    assert result.totals.downloads == 21
  end

  test "restricted viewers only see the reviews, releases and incidents of their apps", %{
    tenant: tenant,
    viewer: viewer
  } do
    other = app_fixture(tenant, %{name: "Other"})
    review!(tenant, other, ~D[2026-10-30], 1)
    release!(tenant, other, "7.7", ~D[2026-10-30])

    result = series(viewer, %{app_ids: [other.id]})
    assert result.buckets == []
    assert result.availability.status == :empty

    own = series(viewer)
    assert own.totals.review_count == 4
    assert Enum.map(own.releases, & &1.version) == ["2.0"]
  end

  test "another tenant sees nothing", %{app: app} do
    b_admin = SalesFixtures.actor_for(TestTenants.b(), "admin")
    result = series(b_admin, %{app_ids: [app.id]})
    assert result.totals.downloads == nil
    assert result.releases == []
    assert result.incidents == []
  end
end
