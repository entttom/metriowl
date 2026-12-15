defmodule MetriOwlWeb.Insights.RatingDistributionAPITest do
  @moduledoc """
  `insights_rating_distribution_get` (spec `api/rest-v1`, „Sternverteilung“, task 2.7 of `add-mobile-apps`): reviews
  per star rating of an app in a period, the sum is all reviews of the period, apps without access and apps of another
  tenant are 404.
  """
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.IntelligenceFixtures
  import MetriOwl.PublicFixtures

  setup do
    a = TestTenants.a()
    app = app_fixture(a, name: "Stars App")
    other = app_fixture(a, name: "Other Stars App")
    now = DateTime.utc_now()

    for {rating, days_ago} <- [{5, 1}, {5, 3}, {4, 10}, {1, 2}, {1, 29}, {3, 45}, {2, 200}] do
      review_fixture(a, app, rating: rating, apple_created_at: DateTime.add(now, -days_ago * 86_400, :second))
    end

    review_fixture(a, other, rating: 5, apple_created_at: now)
    %{a: a, b: TestTenants.b(), app: app, other: other}
  end

  defp get_json(tenant, token, path) do
    build_conn() |> api_headers(tenant, token) |> get("/api" <> path)
  end

  defp counts(data), do: Map.new(data["ratings"], &{&1["rating"], &1["count"]})

  test "30 days by default: a count per star rating, the sum is every review of the period", %{a: a, app: app} do
    viewer = user_fixture(a, role: "viewer")
    token = api_token(a, viewer, ["analytics:read"])

    assert %{"data" => data} =
             a |> get_json(token, "/v1/insights/apps/#{app.id}/rating-distribution") |> json_response(200)

    assert data["appId"] == app.id
    assert data["period"] == 30
    assert counts(data) == %{1 => 2, 2 => 0, 3 => 0, 4 => 1, 5 => 2}
    assert data["total"] == 5
    assert Enum.map(data["ratings"], & &1["rating"]) == [5, 4, 3, 2, 1]
  end

  test "other periods", %{a: a, app: app} do
    token = api_token(a, TestTenants.admin(a), ["analytics:read"])

    for {period, total} <- [{7, 3}, {90, 6}, {365, 7}] do
      %{"data" => data} =
        a
        |> get_json(token, "/v1/insights/apps/#{app.id}/rating-distribution?period=#{period}")
        |> json_response(200)

      assert data["total"] == total
      assert data["total"] == data["ratings"] |> Enum.map(& &1["count"]) |> Enum.sum()
    end

    assert %{"error" => "validation_failed"} =
             a
             |> get_json(token, "/v1/insights/apps/#{app.id}/rating-distribution?period=12")
             |> json_response(422)
  end

  test "an app without access, an unknown app and tenant B answer 404", %{a: a, b: b, app: app, other: other} do
    editor = restricted_user(a, [app.id])
    token = api_token(a, editor, ["analytics:read"])

    assert a |> get_json(token, "/v1/insights/apps/#{app.id}/rating-distribution") |> json_response(200)
    assert a |> get_json(token, "/v1/insights/apps/#{other.id}/rating-distribution") |> json_response(404)
    assert a |> get_json(token, "/v1/insights/apps/missing/rating-distribution") |> json_response(404)

    b_token = full_token(b, TestTenants.admin(b))
    conn = get_json(b, b_token, "/v1/insights/apps/#{app.id}/rating-distribution")
    assert json_response(conn, 404)
    refute conn.resp_body =~ "Stars App"
  end

  test "needs analytics:read", %{a: a, app: app} do
    token = api_token(a, TestTenants.admin(a), ["reviews:read"])

    assert %{"error" => "missing_permission"} =
             a |> get_json(token, "/v1/insights/apps/#{app.id}/rating-distribution") |> json_response(403)
  end
end
