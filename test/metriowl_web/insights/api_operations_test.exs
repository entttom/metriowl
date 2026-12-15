defmodule MetriOwlWeb.Insights.APIOperationsTest do
  @moduledoc """
  REST and MCP operations of the insights area (`MetriOwl.Insights.APIOperations`): analytics and analyst reads
  limited to the accessible apps, admin actions with `analytics:manage`, and no access to data of another tenant.
  """
  use MetriOwlWeb.ConnCase, async: false

  import Ecto.Query
  import MetriOwl.IntelligenceFixtures
  import MetriOwl.PublicFixtures

  setup do
    a = TestTenants.a()
    b = TestTenants.b()
    admin = TestTenants.admin(a)
    app = app_fixture(a, name: "Alpha App")
    other = app_fixture(a, name: "Beta App")
    editor = restricted_user(a, [app.id])
    viewer = user_fixture(a, role: "viewer")

    %{
      a: a,
      b: b,
      app: app,
      other: other,
      admin: admin,
      admin_token: full_token(a, admin),
      editor_token: api_token(a, editor, ["analytics:read"]),
      viewer_token: api_token(a, viewer, ["analytics:read"]),
      b_token: full_token(b, TestTenants.admin(b))
    }
  end

  defp api(method, path, tenant, token, body \\ nil) do
    conn = build_conn() |> api_headers(tenant, token) |> put_req_header("accept", "application/json")

    case body do
      nil ->
        dispatch(conn, MetriOwlWeb.Endpoint, method, "/api" <> path)

      body ->
        conn
        |> put_req_header("content-type", "application/json")
        |> dispatch(MetriOwlWeb.Endpoint, method, "/api" <> path, Jason.encode!(body))
    end
  end

  defp data(conn, status), do: conn |> json_response(status) |> Map.fetch!("data")

  defp mcp(tenant, token, name, args) do
    build_conn()
    |> api_headers(tenant, token)
    |> put_req_header("content-type", "application/json")
    |> post(
      "/api/mcp",
      Jason.encode!(%{jsonrpc: "2.0", id: 1, method: "tools/call", params: %{name: name, arguments: args}})
    )
    |> json_response(200)
  end

  defp report(tenant, app, type, title) do
    create!(tenant, MetriOwl.Insights.InsightReport, %{
      app_id: app && app.id,
      type: type,
      report_key: "#{type}-#{System.unique_integer([:positive])}",
      title: title,
      body_json: ~s({"summary":"ok"})
    })
  end

  test "overview: periods, buckets and only the accessible apps", ctx do
    review_fixture(ctx.a, ctx.app, %{rating: 5})
    review_fixture(ctx.a, ctx.other, %{rating: 1})
    incident_fixture(ctx.a, ctx.other)

    overview = api(:get, "/v1/insights/overview", ctx.a, ctx.viewer_token) |> data(200)
    assert overview["period"] == 30
    assert length(overview["buckets"]) == 12
    assert Enum.any?(overview["openIncidents"], &(&1["appId"] == ctx.other.id))

    assert %{"bucketDays" => 1, "buckets" => buckets} =
             api(:get, "/v1/insights/overview?period=7", ctx.a, ctx.viewer_token) |> data(200)

    assert length(buckets) == 14

    restricted = api(:get, "/v1/insights/overview", ctx.a, ctx.editor_token) |> data(200)
    assert restricted["openIncidents"] == []
    assert Enum.all?(restricted["weeklyRatings"], &(&1["appId"] == ctx.app.id))

    assert api(:get, "/v1/insights/overview?period=12", ctx.a, ctx.viewer_token) |> json_response(422)

    conn = api(:get, "/v1/insights/overview", ctx.b, ctx.b_token)
    refute conn.resp_body =~ ctx.app.id
    refute conn.resp_body =~ ctx.other.id
  end

  test "overview of one app: every figure only for that app, other apps and tenant B are 404", ctx do
    review_fixture(ctx.a, ctx.app, %{rating: 5})
    review_fixture(ctx.a, ctx.app, %{rating: 4})
    review_fixture(ctx.a, ctx.other, %{rating: 1})
    incident_fixture(ctx.a, ctx.other)

    all = api(:get, "/v1/insights/overview", ctx.a, ctx.viewer_token) |> data(200)
    assert all["metrics"]["cur"]["total"] == 3

    one = api(:get, "/v1/insights/overview?app_id=#{ctx.app.id}", ctx.a, ctx.viewer_token) |> data(200)
    assert one["metrics"]["cur"]["total"] == 2
    assert one["metrics"]["cur"]["averageRating"] == 4.5
    assert Map.keys(one["metrics"]["perApp"]) == [ctx.app.id]
    assert one["openIncidents"] == []
    assert Enum.all?(one["weeklyRatings"], &(&1["appId"] == ctx.app.id))

    assert api(:get, "/v1/insights/overview?app_id=#{ctx.other.id}", ctx.a, ctx.editor_token) |> json_response(404)
    assert api(:get, "/v1/insights/overview?app_id=missing", ctx.a, ctx.viewer_token) |> json_response(404)

    conn = api(:get, "/v1/insights/overview?app_id=#{ctx.app.id}", ctx.b, ctx.b_token)
    assert json_response(conn, 404)
    refute conn.resp_body =~ "Alpha App"
  end

  test "reports: filtered by app access and type, team quality only for admins", ctx do
    report(ctx.a, ctx.app, "weekly_voc", "Alpha weekly")
    report(ctx.a, ctx.other, "weekly_voc", "Beta weekly")
    report(ctx.a, nil, "team_quality", "Team quality")

    titles = fn token, query ->
      api(:get, "/v1/insights/reports" <> query, ctx.a, token) |> data(200) |> Enum.map(& &1["title"]) |> Enum.sort()
    end

    assert titles.(ctx.viewer_token, "") == ["Alpha weekly", "Beta weekly"]
    assert titles.(ctx.editor_token, "") == ["Alpha weekly"]
    assert titles.(ctx.admin_token, "?type=team_quality") == ["Team quality"]
    assert titles.(ctx.viewer_token, "?appId=#{ctx.other.id}") == ["Beta weekly"]

    assert [%{"body" => %{"summary" => "ok"}}] =
             api(:get, "/v1/insights/reports?appId=#{ctx.app.id}", ctx.a, ctx.viewer_token) |> data(200)

    assert api(:get, "/v1/insights/reports", ctx.b, ctx.b_token) |> data(200) == []
    assert api(:get, "/v1/insights/fix-verification", ctx.a, ctx.viewer_token) |> data(200) == []
  end

  test "analyst reads: health, risks, questions, stale replies, effectiveness, snapshot, search", ctx do
    for path <- ~w(app-health release-risks unanswered-questions stale-responses response-effectiveness) do
      assert api(:get, "/v1/insights/#{path}", ctx.a, ctx.viewer_token).status == 200, path
    end

    assert %{"issueCosts" => _, "productDebt" => _, "frictionMap" => _} =
             api(:get, "/v1/insights/apps/#{ctx.app.id}/snapshot", ctx.a, ctx.editor_token) |> data(200)

    assert api(:get, "/v1/insights/apps/#{ctx.other.id}/snapshot", ctx.a, ctx.editor_token) |> json_response(404)
    assert api(:get, "/v1/insights/apps/#{ctx.app.id}/snapshot", ctx.b, ctx.b_token) |> json_response(404)

    assert api(:get, "/v1/insights/response-effectiveness?appId=#{ctx.other.id}", ctx.a, ctx.editor_token)
           |> json_response(404)

    review_fixture(ctx.a, ctx.app, %{title: "Crash when syncing", body: "The app crashes when syncing", rating: 1})
    review_fixture(ctx.a, ctx.other, %{title: "Crash in Beta", body: "Crash crash", rating: 1})

    found = api(:get, "/v1/analyst/reviews?q=crash", ctx.a, ctx.editor_token) |> data(200)
    assert %{"plan" => %{}, "reviews" => reviews} = found
    assert Enum.all?(reviews, &(&1["appId"] == ctx.app.id))

    result = mcp(ctx.a, ctx.viewer_token, "analyst_review_search", %{q: "crash", maxResults: 5})
    assert %{"reviews" => _} = result["result"]["structuredContent"]["data"]

    assert api(:get, "/v1/analyst/reviews?q=crash", ctx.b, ctx.b_token) |> data(200) |> Map.get("reviews") == []
  end

  test "facts: admins save and reject, everybody with access reads", ctx do
    body = %{factKey: "pricing.plan", value: "Pro costs 5 €", appId: ctx.app.id, confidence: 80}

    assert %{"error" => "missing_permission"} =
             api(:post, "/v1/analyst/facts", ctx.a, ctx.viewer_token, body) |> json_response(403)

    %{"id" => id} = api(:post, "/v1/analyst/facts", ctx.a, ctx.admin_token, body) |> data(201)

    assert [%{"id" => ^id, "factKey" => "pricing.plan", "appName" => "Alpha App"}] =
             api(:get, "/v1/analyst/facts", ctx.a, ctx.editor_token) |> data(200)

    assert api(:post, "/v1/analyst/facts", ctx.a, ctx.admin_token, %{factKey: "x", value: " "}) |> json_response(422)

    assert api(:get, "/v1/analyst/facts", ctx.b, ctx.b_token) |> data(200) == []
    assert api(:post, "/v1/analyst/facts/#{id}/reject", ctx.b, ctx.b_token) |> json_response(404)

    assert %{"status" => "rejected"} = api(:post, "/v1/analyst/facts/#{id}/reject", ctx.a, ctx.admin_token) |> data(200)
    assert sql_one(ctx.a, from(f in "knowledge_facts", where: f.id == ^id, select: f.status)) == "rejected"
    assert api(:get, "/v1/analyst/facts", ctx.a, ctx.admin_token) |> data(200) == []
    assert api(:post, "/v1/analyst/facts/missing/reject", ctx.a, ctx.admin_token) |> json_response(404)
  end

  test "simulations, recalculations and evidence share links (admins)", ctx do
    assert %{} =
             api(:post, "/v1/analyst/simulations/approval-policy", ctx.a, ctx.admin_token, %{
               maxRating: 2,
               requireAdmin: true,
               days: 30
             })
             |> data(200)

    assert %{} =
             api(:post, "/v1/analyst/simulations/sla", ctx.a, ctx.admin_token, %{appId: ctx.app.id, hours: 12})
             |> data(200)

    assert [_, _] = api(:get, "/v1/analyst/simulations", ctx.a, ctx.admin_token) |> data(200)
    assert api(:get, "/v1/analyst/simulations", ctx.a, ctx.viewer_token) |> json_response(403)
    assert api(:get, "/v1/analyst/simulations", ctx.b, ctx.b_token) |> data(200) == []

    assert api(:post, "/v1/analyst/simulations/sla", ctx.a, ctx.viewer_token, %{appId: ctx.app.id})
           |> json_response(403)

    assert %{"graph" => _} = api(:post, "/v1/analyst/refresh", ctx.a, ctx.admin_token) |> data(200)
    assert %{} = api(:post, "/v1/insights/reports/run", ctx.a, ctx.admin_token) |> data(200)
    assert api(:post, "/v1/insights/reports/run", ctx.a, ctx.editor_token) |> json_response(403)

    pack =
      create!(ctx.a, MetriOwl.Intelligence.EvidencePack, %{
        app_id: ctx.app.id,
        entity_type: "incident",
        entity_id: "i1",
        title: "Pack",
        body_json: "{}"
      })

    conn =
      api(:post, "/v1/analyst/evidence-packs/#{pack.id}/shares", ctx.a, ctx.admin_token, %{password: "open sesame"})

    assert %{"url" => url} = data(conn, 201)
    assert url =~ "http"
    refute conn.resp_body =~ "open sesame"

    assert api(:post, "/v1/analyst/evidence-packs/#{pack.id}/shares", ctx.b, ctx.b_token, %{password: "x"}).status in [
             404,
             422
           ]

    assert %{"revoked" => 1} =
             api(:delete, "/v1/analyst/evidence-packs/#{pack.id}/shares", ctx.a, ctx.admin_token) |> data(200)
  end
end
