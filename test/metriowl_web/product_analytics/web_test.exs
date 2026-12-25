defmodule MetriOwlWeb.ProductAnalytics.WebTest do
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.ProductAnalyticsFixtures
  import MetriOwl.PublicFixtures

  alias MetriOwl.Accounts.UserAppAccess
  alias MetriOwl.ProductAnalytics.{Features, Keys}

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
      assert [%{"appId" => id}] = apps["result"]["structuredContent"]["data"]
      assert id == app.id
    end
  end

  describe "usage tools of an app without installation ids" do
    # Nur wenige Ereignisse, eine Version "2.0 (1)", keine `installation_id`: `activeInstallations` ist null.
    setup %{tenant: t} do
      app = app_fixture(t, %{name: "Neu"})
      key = key_fixture(t, app)
      session = swift_session_id()

      ingest!(key, [
        swift_event("app_started", session_id: session, version: "2.0", build: "1"),
        swift_event("export_done", session_id: session, version: "2.0", build: "1", props: %{"rows" => 3})
      ])

      {:ok, resolved} = Keys.resolve(key.key)

      {:ok, _} =
        MetriOwl.ProductAnalytics.ErrorReports.ingest(resolved, %{
          "errorMessage" => "Timeout",
          "errorType" => "URLError",
          "sessionId" => session,
          "appVersion" => "2.0"
        })

      token = api_token(t, TestTenants.admin(t), ["analytics:read", "usage:read"])
      %{new_app: app, token: token, session: session}
    end

    defp call_tool(tenant, token, name, args),
      do: rpc(tenant, token, %{method: "tools/call", params: %{name: name, arguments: args}})

    test "usage_versions returns the releases with their date ranges", %{tenant: t, token: token, new_app: app} do
      response = call_tool(t, token, "usage_versions", %{appId: app.id, range: "90d", debug: "1"})

      assert %{"breakdown" => [%{"activeInstallations" => nil}], "releases" => [release]} =
               response["result"]["structuredContent"]

      today = Date.utc_today()

      assert %{"version" => "2.0", "firstSeen" => first_seen, "adoption" => nil} = release
      assert first_seen == Date.to_iso8601(today)
      assert %{"avgDailyActive" => nil} = release["after"]

      # Zeiträume stehen wie in `/api/v1/sales/apps/:app_id/releases` als `[von, bis]`.
      assert release["ranges"] == %{
               "before" => Enum.map([-14, -1], &(today |> Date.add(&1) |> Date.to_iso8601())),
               "after" => [first_seen, first_seen]
             }
    end

    # Jedes Werkzeug muss kodierbar sein und MCP-konform ein Objekt als `structuredContent` liefern.
    test "every usage tool answers with an object", %{tenant: t, token: token, new_app: app, session: session} do
      args = %{
        "usage_events" => %{appId: app.id, event: "export_done"},
        "usage_breakdown" => %{appId: app.id, by: "version"}
      }

      calls =
        Enum.map(MetriOwl.ProductAnalytics.Tools.definitions(), &{&1.name, Map.get(args, &1.name, %{appId: app.id})}) ++
          [{"usage_sessions", %{appId: app.id, sessionId: session}}]

      for {name, arguments} <- calls do
        response = call_tool(t, token, name, arguments)

        assert %{"result" => %{"content" => [%{"type" => "text"}], "structuredContent" => structured} = result} =
                 response,
               "#{name}: #{inspect(response)}"

        refute result["isError"], "#{name}: #{inspect(result)}"
        assert is_map(structured), "#{name}: #{inspect(structured)}"
      end
    end

    test "REST /api/v1/usage/versions answers for the same filters", %{tenant: t, token: token, new_app: app} do
      for by <- ~w(version build) do
        path = "/api/v1/usage/versions?appId=#{app.id}&range=90d&debug=1&by=#{by}"
        assert %{"data" => [%{"activeInstallations" => nil}]} = get_api(t, token, path) |> json_response(200)
      end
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

    test "all apps: comparison instead of versions, no version filter, app column in lists", %{
      conn: conn,
      tenant: t,
      viewer: viewer,
      app: app,
      hidden: hidden
    } do
      admin = log_in_user(conn, t, TestTenants.admin(t))

      {:ok, view, _} = live(admin, "/usage?version=2.4.0")
      html = render_async(view, 10_000)
      assert has_element?(view, "#usage-block-apps tr[data-app='#{app.id}'] a[href*='app=#{app.id}']", "Timai")
      assert has_element?(view, "#usage-block-apps tr[data-app='#{hidden.id}']", "Hidden")
      refute has_element?(view, "#usage-versions-title")
      refute has_element?(view, "#usage-builds-title")
      refute has_element?(view, "#usage-filters input[name=version]")
      refute has_element?(view, "[data-export-kind=versions]")
      refute html =~ "version=2.4.0"

      # choosing an app brings versions and builds back
      view |> element("#usage-block-apps tr[data-app='#{app.id}'] a") |> render_click()
      render_async(view, 10_000)
      assert has_element?(view, "#usage-versions-title")
      assert has_element?(view, "#usage-builds-title")
      assert has_element?(view, "#usage-filters input[name=version]")
      refute has_element?(view, "#usage-block-apps")

      for tab <- ~w(sessions live) do
        {:ok, view, _} = live(admin, "/usage?tab=#{tab}&debug=1")
        render_async(view, 10_000)
        assert has_element?(view, "table td", "Timai")
        assert has_element?(view, "table td", "Hidden")
        {:ok, view, _} = live(admin, "/usage?tab=#{tab}&debug=1&app=#{app.id}")
        render_async(view, 10_000)
        refute has_element?(view, "table td", "Timai")
      end

      # one accessible app: nothing is mixed
      {:ok, view, _} = build_conn() |> log_in_user(t, viewer) |> live("/usage")
      render_async(view, 10_000)
      assert has_element?(view, "#usage-versions-title")
      refute has_element?(view, "#usage-block-apps")
    end

    test "a hidden block can be shown again", %{conn: conn, tenant: t, app: app} do
      {:ok, view, _} = conn |> log_in_user(t, TestTenants.admin(t)) |> live("/usage?app=#{app.id}")
      render_async(view, 10_000)
      render_click(view, "customize")
      render_hook(view, "block_hide", %{"id" => "regions"})
      render_async(view, 10_000)
      refute has_element?(view, "#usage-block-regions")

      view |> element("#usage-customize [data-show-block=regions]:not([disabled])") |> render_click()
      render_async(view, 10_000)
      assert has_element?(view, "#usage-block-regions")
    end

    test "retention always shows one app, the other tabs keep all apps", %{conn: conn, tenant: t} do
      {:ok, view, _} = conn |> log_in_user(t, TestTenants.admin(t)) |> live("/usage?tab=retention")
      render_async(view, 10_000)
      refute has_element?(view, "#usage-filters select[name=app] option[value='']")
      assert has_element?(view, "#usage-filters select[name=app] option[selected]")
      refute has_element?(view, ".tabs a[href*='app=']")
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

      assert_raise MetriOwlWeb.ReviewsLive.NotFoundError, fn -> live(conn, "/usage/apps/#{hidden.id}") end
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

      assert MetriOwl.ProductAnalytics.Config.get(t.id).raw_retention_days == 90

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
      assert response(daily, 200) =~ "date,users,active_installations"
      assert ["text/csv; charset=utf-8"] = get_resp_header(daily, "content-type")

      assert build_conn()
             |> log_in_user(t, viewer)
             |> get("/api/usage/export?kind=daily&app=#{hidden.id}")
             |> response(404)

      # version numbers and cohorts of several apps are not mixed
      admin = fn path -> build_conn() |> log_in_user(t, TestTenants.admin(t)) |> get(path) end

      for kind <- ~w(versions builds retention) do
        assert admin.("/api/usage/export?kind=#{kind}") |> response(400)
        assert admin.("/api/usage/export?kind=#{kind}&app=#{app.id}") |> response(200)
        assert build_conn() |> log_in_user(t, viewer) |> get("/api/usage/export?kind=#{kind}") |> response(200)
      end

      cross =
        build_conn()
        |> log_in_user(t, viewer)
        |> put_req_header("sec-fetch-site", "cross-site")
        |> get("/api/usage/export?kind=daily")

      assert cross.status == 403
    end
  end
end
