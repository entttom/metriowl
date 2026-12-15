defmodule MetriOwlWeb.ProductAnalytics.UsageAppAPITest do
  @moduledoc """
  `usage_app_overview_get`, `usage_app_versions_get` and `usage_app_errors_list` (spec `api/rest-v1`, „Nutzungszahlen
  einer App“, task 2.7 of `add-mobile-apps`): figures of one app with `usage:read`, `configured: false` for an app
  without product analytics, 404 for an app without access and for tenant B.
  """
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.ProductAnalyticsFixtures
  import MetriOwl.PublicFixtures

  alias MetriOwl.ProductAnalytics.Keys

  setup do
    a = TestTenants.a()
    app = app_fixture(a, name: "Usage App A")
    bare = app_fixture(a, name: "Usage App Without Analytics")
    key = key_fixture(a, app)
    {:ok, resolved} = Keys.resolve(key.key)
    at = DateTime.add(DateTime.utc_now(), -120)

    for {version, n} <- [{"2.4.0", 3}, {"2.3.1", 1}], _ <- 1..n do
      install = installation_id()
      session = swift_session_id(at)

      ingest!(key, [
        swift_event("app_started",
          at: at,
          session_id: session,
          version: version,
          props: %{"installation_id" => install}
        ),
        swift_event("paywall_shown",
          at: DateTime.add(at, 20),
          session_id: session,
          version: version,
          props: %{"installation_id" => install}
        )
      ])
    end

    for _ <- 1..2 do
      {:ok, _} =
        MetriOwl.ProductAnalytics.ErrorReports.ingest(resolved, %{
          "errorMessage" => "Decoding failed",
          "errorType" => "DecodingError",
          "severity" => "fatal",
          "appVersion" => "2.4.0"
        })
    end

    {:ok, _} =
      MetriOwl.ProductAnalytics.ErrorReports.ingest(resolved, %{"errorMessage" => "Timeout", "errorType" => "URLError"})

    viewer = user_fixture(a, role: "viewer")
    %{a: a, b: TestTenants.b(), app: app, bare: bare, token: api_token(a, viewer, ["usage:read"])}
  end

  defp get_json(tenant, token, path), do: build_conn() |> api_headers(tenant, token) |> get("/api" <> path)

  test "overview: active installations per window, sessions and events of the app", %{a: a, app: app, token: token} do
    assert %{"data" => data} = a |> get_json(token, "/v1/usage/apps/#{app.id}/overview") |> json_response(200)

    assert %{"appId" => app_id, "configured" => true, "range" => "30d", "appName" => "Usage App A"} = data
    assert app_id == app.id
    assert %{"d1" => 4, "d7" => 4, "d30" => 4} = data["activeInstallations"]
    assert %{"sessions" => 4, "events" => 8} = data["current"]
    assert is_map(data["change"])

    assert %{"data" => %{"range" => "7d"}} =
             a |> get_json(token, "/v1/usage/apps/#{app.id}/overview?range=7d") |> json_response(200)
  end

  test "versions: usage by app version", %{a: a, app: app, token: token} do
    assert %{"data" => %{"configured" => true, "versions" => versions}} =
             a |> get_json(token, "/v1/usage/apps/#{app.id}/versions") |> json_response(200)

    assert %{"2.4.0" => 3, "2.3.1" => 1} == Map.new(versions, &{&1["version"], &1["activeInstallations"]})
  end

  test "errors: most frequent error groups first, size limits them", %{a: a, app: app, token: token} do
    assert %{"data" => %{"configured" => true, "total" => 2, "errors" => [top, _]}} =
             a |> get_json(token, "/v1/usage/apps/#{app.id}/errors") |> json_response(200)

    assert %{"errorType" => "DecodingError", "count" => 2} = top

    assert %{"data" => %{"errors" => [_]}} =
             a |> get_json(token, "/v1/usage/apps/#{app.id}/errors?size=1") |> json_response(200)
  end

  test "an app without product analytics answers 200 with configured: false", %{a: a, bare: bare, token: token} do
    for op <- ~w(overview versions errors) do
      assert %{"data" => data} = a |> get_json(token, "/v1/usage/apps/#{bare.id}/#{op}") |> json_response(200)
      assert data["configured"] == false
      refute Map.has_key?(data, "current")
      refute Map.has_key?(data, "versions")
      refute Map.has_key?(data, "errors")
    end
  end

  test "a key without data counts as set up", %{a: a, bare: bare, token: token} do
    key_fixture(a, bare)

    assert %{"data" => %{"configured" => true, "current" => %{"events" => 0}}} =
             a |> get_json(token, "/v1/usage/apps/#{bare.id}/overview") |> json_response(200)
  end

  test "an app without access, an unknown app and tenant B answer 404", %{a: a, b: b, app: app, bare: bare} do
    restricted = user_fixture(a, role: "editor", access_all_apps: false)
    MetriOwl.Fixtures.create!(a, MetriOwl.Accounts.UserAppAccess, %{user_id: restricted.id, app_id: bare.id})
    token = api_token(a, restricted, ["usage:read"])
    b_token = full_token(b, TestTenants.admin(b))

    for op <- ~w(overview versions errors) do
      assert a |> get_json(token, "/v1/usage/apps/#{app.id}/#{op}") |> json_response(404)
      assert a |> get_json(token, "/v1/usage/apps/missing/#{op}") |> json_response(404)
      assert a |> get_json(token, "/v1/usage/apps/#{bare.id}/#{op}") |> json_response(200)

      conn = get_json(b, b_token, "/v1/usage/apps/#{app.id}/#{op}")
      assert json_response(conn, 404)
      refute conn.resp_body =~ "Usage App A"
    end
  end

  test "needs usage:read", %{a: a, app: app} do
    token = api_token(a, TestTenants.admin(a), ["analytics:read"])

    assert %{"error" => "missing_permission"} =
             a |> get_json(token, "/v1/usage/apps/#{app.id}/overview") |> json_response(403)
  end
end
