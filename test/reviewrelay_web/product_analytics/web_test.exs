defmodule ReviewRelayWeb.ProductAnalytics.WebTest do
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.ProductAnalyticsFixtures
  import ReviewRelay.PublicFixtures

  alias ReviewRelay.Accounts.UserAppAccess
  alias ReviewRelay.ProductAnalytics.{Features, Keys}

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant, %{name: "Timai"})
    hidden = app_fixture(tenant, %{name: "Hidden"})
    key = key_fixture(tenant, app)
    hidden_key = key_fixture(tenant, hidden)

    for {install, name} <- [{"install-aaaa", "app_started"}, {"install-bbbb", "absence_created"}] do
      ingest!(key, [swift_event(name, props: %{"installation_id" => install})])
    end

    ingest!(key, [
      swift_event("feature_state", props: %{"installation_id" => "install-aaaa", "absences" => 1, "ai" => 0})
    ])

    ingest!(hidden_key, [swift_event("secret_event", props: %{"installation_id" => "install-zzzz"})])

    {:ok, _} =
      Features.save(admin_actor(tenant), %{
        app_id: app.id,
        key: "absences",
        label: "Abwesenheiten",
        usage_events: "absence_created"
      })

    viewer = user_fixture(tenant, %{role: "viewer", access_all_apps: false})
    create!(tenant, UserAppAccess, %{user_id: viewer.id, app_id: app.id})

    %{tenant: tenant, app: app, hidden: hidden, key: key, viewer: viewer}
  end

  defp get_api(tenant, token, path) do
    build_conn() |> api_headers(tenant, token) |> get(path)
  end

  describe "REST /api/v1/usage" do
    test "needs the usage:read scope", %{tenant: t, viewer: viewer} do
      token = api_token(t, viewer, ["analytics:read"])
      assert get_api(t, token, "/api/v1/usage/apps").status == 401
    end

    test "returns only the apps and data the token user may access", %{
      tenant: t,
      viewer: viewer,
      app: app,
      hidden: hidden
    } do
      token = api_token(t, viewer, ["usage:read"])

      assert %{"data" => apps} = get_api(t, token, "/api/v1/usage/apps") |> json_response(200)
      assert Enum.map(apps, & &1["appId"]) == [app.id]

      assert %{"data" => %{"current" => current, "windows" => %{"d1" => 2}}} =
               get_api(t, token, "/api/v1/usage/overview?appId=#{app.id}") |> json_response(200)

      assert current["activeInstallations"] == 2

      # "all apps" for this viewer = their apps only
      assert %{"data" => %{"current" => %{"events" => 3}}} =
               get_api(t, token, "/api/v1/usage/overview") |> json_response(200)

      assert get_api(t, token, "/api/v1/usage/overview?appId=#{hidden.id}").status == 404
      assert get_api(t, token, "/api/v1/usage/events?appId=#{hidden.id}").status == 404
      assert get_api(t, token, "/api/v1/usage/features?appId=#{hidden.id}").status == 404
      assert get_api(t, token, "/api/v1/usage/retention?appId=#{hidden.id}").status == 404

      assert %{"data" => %{"top" => top}} = get_api(t, token, "/api/v1/usage/events") |> json_response(200)
      refute Enum.any?(top, &(&1["name"] == "secret_event"))

      assert %{"data" => %{"features" => [%{"key" => "absences", "enabled" => 1}]}} =
               get_api(t, token, "/api/v1/usage/features?appId=#{app.id}") |> json_response(200)

      assert %{"error" => "app_required"} = get_api(t, token, "/api/v1/usage/features") |> json_response(400)

      assert %{"data" => [_ | _]} =
               get_api(t, token, "/api/v1/usage/daily?appId=#{app.id}&range=7d") |> json_response(200)

      assert %{"data" => [_ | _]} = get_api(t, token, "/api/v1/usage/versions?appId=#{app.id}") |> json_response(200)
    end

    test "a token of tenant B cannot read tenant A", %{app: app} do
      b = TestTenants.b()
      token = api_token(b, TestTenants.admin(b), ["usage:read"])

      assert %{"data" => %{"current" => %{"events" => 0}}} =
               get_api(b, token, "/api/v1/usage/overview?appId=#{app.id}") |> json_response(200)

      assert %{"data" => []} = get_api(b, token, "/api/v1/usage/apps") |> json_response(200)
    end
  end

  # A failed tool call: JSON-RPC error -32000 or, with the newer transport, a result with `isError: true`.
  defp tool_failure(%{"error" => %{"code" => -32_000, "message" => message}}), do: message
  defp tool_failure(%{"result" => %{"isError" => true, "content" => [%{"text" => text} | _]}}), do: text

  describe "MCP" do
    defp rpc(tenant, token, body) do
      build_conn()
      |> api_headers(tenant, token)
      |> put_req_header("content-type", "application/json")
      |> post("/api/mcp", Jason.encode!(Map.merge(%{jsonrpc: "2.0", id: 1}, body)))
      |> json_response(200)
    end

    test "usage tools are listed and callable only with usage:read", %{
      tenant: t,
      viewer: viewer,
      app: app,
      hidden: hidden
    } do
      without = api_token(t, viewer, ["analytics:read"])
      with_scope = api_token(t, viewer, ["analytics:read", "usage:read"])

      names = fn token -> rpc(t, token, %{method: "tools/list"})["result"]["tools"] |> Enum.map(& &1["name"]) end
      refute "usage_overview" in names.(without)

      assert ~w(usage_active_installations usage_apps usage_events usage_features usage_overview usage_retention usage_versions) --
               names.(with_scope) == []

      assert %{"error" => %{"code" => -32_001}} =
               rpc(t, without, %{method: "tools/call", params: %{name: "usage_overview", arguments: %{}}})

      result =
        rpc(t, with_scope, %{
          method: "tools/call",
          params: %{name: "usage_active_installations", arguments: %{appId: app.id}}
        })

      assert %{"windows" => %{"d1" => 2}} = result["result"]["structuredContent"]

      denied =
        rpc(t, with_scope, %{method: "tools/call", params: %{name: "usage_features", arguments: %{appId: hidden.id}}})

      assert tool_failure(denied) == "App not found or not authorized"

      apps = rpc(t, with_scope, %{method: "tools/call", params: %{name: "usage_apps", arguments: %{}}})
      assert [%{"appId" => id}] = apps["result"]["structuredContent"]
      assert id == app.id
    end
  end

  describe "dashboard" do
    test "every tab renders for a viewer with app access", %{conn: conn, tenant: t, viewer: viewer, app: app} do
      conn = log_in_user(conn, t, viewer)

      for tab <- ~w(overview events features retention) do
        {:ok, view, _html} = live(conn, "/usage?tab=#{tab}&app=#{app.id}")
        html = render_async(view, 10_000)
        assert html =~ "Timai"
        refute html =~ "Hidden"
        refute html =~ "secret_event"
      end

      {:ok, view, _} = live(conn, "/usage?tab=events&app=#{app.id}&event=absence_created")
      assert render_async(view, 10_000) =~ "absence_created"

      {:ok, view, _} = live(conn, "/usage?tab=features&app=#{app.id}")
      assert render_async(view, 10_000) =~ "Abwesenheiten"
    end

    test "an inaccessible app shows no data", %{conn: conn, tenant: t, viewer: viewer, hidden: hidden} do
      {:ok, view, _} = conn |> log_in_user(t, viewer) |> live("/usage?app=#{hidden.id}")
      html = render_async(view, 10_000)
      refute html =~ "secret_event"
      assert html =~ "Kein Zugriff" or html =~ "No access"
    end

    test "filters patch the URL", %{conn: conn, tenant: t, viewer: viewer, app: app} do
      {:ok, view, _} = conn |> log_in_user(t, viewer) |> live("/usage?app=#{app.id}")
      render_async(view, 10_000)

      view
      |> form("#usage-filters", %{"platform" => "ios", "version" => "2.4.0", "app" => app.id})
      |> render_change()

      assert_patch(view)
    end

    test "app overview renders and 404s for inaccessible apps", %{
      conn: conn,
      tenant: t,
      viewer: viewer,
      app: app,
      hidden: hidden
    } do
      conn = log_in_user(conn, t, viewer)
      {:ok, view, _} = live(conn, "/usage/apps/#{app.id}")
      html = render_async(view, 10_000)
      assert html =~ "Timai"
      assert html =~ "2.4.0"

      assert_raise ReviewRelayWeb.ReviewsLive.NotFoundError, fn -> live(conn, "/usage/apps/#{hidden.id}") end
    end
  end

  describe "settings" do
    test "non-admins are sent away", %{conn: conn, tenant: t, viewer: viewer} do
      assert {:error, {_, %{to: "/" <> _}}} = conn |> log_in_user(t, viewer) |> live("/settings/usage")
    end

    test "admins create, rotate, pause and revoke keys", %{conn: conn, tenant: t, app: app} do
      admin = TestTenants.admin(t)
      {:ok, view, html} = conn |> log_in_user(t, admin) |> live("/settings/usage")
      assert html =~ "A-SH-"

      view |> form("#create-key", %{"app_id" => app.id, "platform" => "android", "label" => "prod"}) |> render_submit()

      key = Enum.find(Keys.list(admin_actor(t)), &(&1.platform == "android"))
      assert key.label == "prod"
      assert Keys.valid_format?(key.key)
      assert render(view) =~ key.key

      view |> element("button[phx-click='disable_key'][phx-value-id='#{key.id}']") |> render_click()
      assert Keys.get(admin_actor(t), key.id).status == "disabled"

      view |> element("button[phx-click='enable_key'][phx-value-id='#{key.id}']") |> render_click()
      view |> form("#rotate-#{key.id}", %{"grace_days" => "0"}) |> render_submit()
      assert Keys.get(admin_actor(t), key.id).status == "revoked"

      [new_key] = Enum.filter(Keys.list(admin_actor(t)), &(&1.platform == "android" and &1.status == "active"))
      view |> element("button[phx-click='revoke_key'][phx-value-id='#{new_key.id}']") |> render_click()
      assert Keys.get(admin_actor(t), new_key.id).status == "revoked"
    end

    test "admins save settings and features", %{conn: conn, tenant: t, app: app} do
      {:ok, view, _} = conn |> log_in_user(t, TestTenants.admin(t)) |> live("/settings/usage")

      view
      |> form("#usage-settings", %{"raw_retention_days" => "90", "store_debug_events" => "true"})
      |> render_submit()

      assert ReviewRelay.ProductAnalytics.Config.get(t.id).raw_retention_days == 90

      view
      |> form("#new-feature", %{
        "label" => "Ausgaben",
        "key" => "expenses",
        "app_id" => app.id,
        "usage_events" => "expense_created"
      })
      |> render_submit()

      assert Enum.any?(
               Features.list_all(admin_actor(t)),
               &(&1.key == "expenses" and &1.usage_events == ["expense_created"])
             )
    end
  end

  describe "CSV export" do
    test "exports aggregated figures of accessible apps only", %{
      conn: conn,
      tenant: t,
      viewer: viewer,
      app: app,
      hidden: hidden
    } do
      conn = log_in_user(conn, t, viewer)

      csv = conn |> get("/api/usage/export?kind=events") |> response(200)
      assert csv =~ "event,events,previous_events"
      assert csv =~ "absence_created"
      refute csv =~ "secret_event"
      refute csv =~ "install-"

      daily = build_conn() |> log_in_user(t, viewer) |> get("/api/usage/export?kind=daily&app=#{app.id}&range=7d")
      assert response(daily, 200) =~ "date,active_installations"
      assert ["text/csv; charset=utf-8"] = get_resp_header(daily, "content-type")

      assert build_conn()
             |> log_in_user(t, viewer)
             |> get("/api/usage/export?kind=daily&app=#{hidden.id}")
             |> response(404)

      cross =
        build_conn()
        |> log_in_user(t, viewer)
        |> put_req_header("sec-fetch-site", "cross-site")
        |> get("/api/usage/export?kind=daily")

      assert cross.status == 403
    end
  end
end
