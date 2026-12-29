defmodule MetriOwlWeb.Sales.LastDayAPITest do
  @moduledoc """
  The figures of one day (capability `last-day`, spec `mobile/app-metrics`): `period=1` of the sales and ratings reads
  and `range=last_day` of the usage reads all mean the last day the stores have delivered, compared with the day before.
  """
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.ProductAnalyticsFixtures, only: [key_fixture: 2]
  import MetriOwl.PublicFixtures

  alias MetriOwl.Sales.Filters
  alias MetriOwl.SalesIntelFixtures

  setup do
    a = TestTenants.a()
    app = app_fixture(a, name: "Last Day App")
    last = Date.add(Filters.pacific_today(), -3)
    source = SalesIntelFixtures.source!(a, %{sales_synced_through: last})
    SalesIntelFixtures.download_series(a, source, app, Date.add(last, -20), last, &if(&1 == last, do: 9, else: 3))
    open_matrix!(a)
    token = api_token(a, TestTenants.admin(a), ["sales:read", "analytics:read", "usage:read"])
    %{a: a, app: app, last: last, day: Date.to_iso8601(last), token: token}
  end

  defp data(ctx, path) do
    conn = build_conn() |> api_headers(ctx.a, ctx.token) |> get("/api" <> path)
    json_response(conn, 200)["data"]
  end

  defp review_at(ctx, rating, day, time) do
    review_fixture(ctx.a, ctx.app, rating: rating, apple_created_at: DateTime.new!(day, time))
  end

  test "sales: only the last delivered day, the change to the day before and 14 days for the chart", ctx do
    overview = data(ctx, "/v1/sales/overview?period=1")

    assert overview["day"] == ctx.day
    assert overview["kpis"]["current"]["firstDownloads"] == 9
    assert overview["kpis"]["previous"]["firstDownloads"] == 3
    assert overview["kpis"]["delta"]["firstDownloads"]["abs"] == 6
    assert [%{"date" => date}] = overview["series"]
    assert date == ctx.day
    assert length(overview["trend"]) == 14
    assert List.last(overview["trend"])["date"] == ctx.day
    assert List.last(overview["trend"])["firstDownloads"] == 9

    assert [%{"firstDownloads" => 9}] = data(ctx, "/v1/sales/countries?period=1")
  end

  test "sales: a delivered day without any sale is zero, a day no report covers stays unknown", ctx do
    quiet = app_fixture(ctx.a, name: "Quiet App")
    overview = data(ctx, "/v1/sales/overview?period=1&apps=#{quiet.id}")
    assert overview["day"] == ctx.day
    assert overview["kpis"]["current"]["unitsSold"] == 0

    missing = Date.to_iso8601(Date.add(ctx.last, 1))
    overview = data(ctx, "/v1/sales/overview?from=#{missing}&to=#{missing}")
    assert overview["kpis"]["current"]["unitsSold"] == nil
  end

  test "sales: other periods stay as they were", ctx do
    overview = data(ctx, "/v1/sales/overview?period=7")
    refute Map.has_key?(overview, "day")
    refute Map.has_key?(overview, "trend")
  end

  test "ratings: the reviews of the same day from midnight to midnight (UTC)", ctx do
    before = Date.add(ctx.last, -1)
    review_at(ctx, 5, ctx.last, ~T[00:00:00])
    review_at(ctx, 4, ctx.last, ~T[23:59:59])
    review_at(ctx, 1, before, ~T[23:59:59])
    review_at(ctx, 2, Date.add(ctx.last, 1), ~T[00:00:00])

    overview = data(ctx, "/v1/insights/overview?period=1&app_id=#{ctx.app.id}")
    assert overview["day"] == ctx.day
    assert %{"total" => 2, "averageRating" => 4.5} = overview["metrics"]["cur"]
    assert %{"total" => 1, "averageRating" => 1.0} = overview["metrics"]["prev"]
    assert overview["bucketDays"] == 1
    assert length(overview["buckets"]) == 14
    assert String.starts_with?(List.last(overview["buckets"])["to"], ctx.day)
    assert List.last(overview["metrics"]["buckets"])["count"] == 2

    stars = data(ctx, "/v1/insights/apps/#{ctx.app.id}/rating-distribution?period=1")
    assert stars["day"] == ctx.day
    assert stars["total"] == 2
  end

  test "usage: the same day", ctx do
    key_fixture(ctx.a, ctx.app)

    for op <- ~w(overview versions errors) do
      usage = data(ctx, "/v1/usage/apps/#{ctx.app.id}/#{op}?range=last_day")
      assert {usage["range"], usage["from"], usage["to"]} == {"last_day", ctx.day, ctx.day}
    end
  end
end
