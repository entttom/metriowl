defmodule ReviewRelayWeb.ProductAnalytics.ExtensionsTest do
  @moduledoc "Numeric properties, build breakdown, feature flags, live view and raw export."
  use ReviewRelayWeb.ConnCase, async: false

  require Ash.Query

  import ReviewRelay.ProductAnalyticsFixtures
  import ReviewRelay.PublicFixtures

  alias ReviewRelay.Accounts.UserAppAccess
  alias ReviewRelay.ProductAnalytics.{Events, Filters, Flags, Live, Metrics}

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant, %{name: "Timai"})
    hidden = app_fixture(tenant, %{name: "Hidden"})
    key = key_fixture(tenant, app)
    session = swift_session_id()

    for {ms, build} <- [{100, "240"}, {200, "240"}, {600, "241"}] do
      ingest!(key, [
        swift_event("ai_generation_completed",
          session_id: session,
          build: build,
          props: %{"installation_id" => "install-#{build}x", "duration_ms" => ms, "model" => "small"}
        )
      ])
    end

    viewer = user_fixture(tenant, %{role: "viewer", access_all_apps: false})
    create!(tenant, UserAppAccess, %{user_id: viewer.id, app_id: app.id})

    %{tenant: tenant, app: app, hidden: hidden, key: key, session: session, viewer: viewer, admin: admin_actor(tenant)}
  end

  defp filters(app, params \\ %{}), do: Filters.parse(Map.merge(%{"app" => app.id}, params))

  test "numeric properties: count, sum, average, median, min, max", %{admin: admin, app: app} do
    assert [%{key: "duration_ms", count: 3, sum: 900.0, avg: 300.0, median: 200.0, min: 100.0, max: 600.0}] =
             Events.numeric_properties(admin, filters(app, %{"event" => "ai_generation_completed"}))

    assert [] = Events.numeric_properties(admin, filters(app, %{"event" => "unknown"}))

    # with a property filter only matching events count
    assert [%{count: 3}] =
             Events.numeric_properties(
               admin,
               filters(app, %{"event" => "ai_generation_completed", "prop_key" => "model", "prop_value" => "small"})
             )
  end

  test "breakdown by build number", %{admin: admin, app: app} do
    rows = Metrics.breakdown(admin, filters(app), :app_build)
    assert Enum.sort(Enum.map(rows, &{&1.value, &1.events})) == [{"2.4.0 (240)", 2}, {"2.4.0 (241)", 1}]
  end

  describe "feature flags" do
    test "admins manage flags; apps read them with the key, per environment", %{
      conn: conn,
      admin: admin,
      app: app,
      key: key,
      tenant: t
    } do
      editor = actor(t, user_fixture(t, %{role: "editor"}))
      assert {:error, _} = Flags.save(editor, %{app_id: app.id, key: "x", value: "1"})
      assert {:error, _} = Flags.save(admin, %{app_id: app.id, key: "bad key", value: "1"})

      {:ok, _} = Flags.save(admin, %{app_id: app.id, key: "new_onboarding", value: "on", environment: ""})
      {:ok, _} = Flags.save(admin, %{app_id: app.id, key: "paywall", value: "a", environment: ""})
      {:ok, _} = Flags.save(admin, %{app_id: app.id, key: "paywall", value: "debug-b", environment: "debug"})
      {:ok, off} = Flags.save(admin, %{app_id: app.id, key: "hidden", value: "x", environment: ""})
      {:ok, _} = Flags.save(admin, %{id: off.id, enabled: false})

      release =
        conn |> put_req_header("app-key", key.key) |> get("/api/v0/feature-flags") |> json_response(200)

      assert Enum.sort_by(release, & &1["key"]) == [
               %{"key" => "new_onboarding", "value" => "on", "environment" => ""},
               %{"key" => "paywall", "value" => "a", "environment" => ""}
             ]

      debug =
        build_conn()
        |> put_req_header("app-key", key.key)
        |> get("/api/v0/feature-flags?environment=debug")
        |> json_response(200)

      assert %{"value" => "debug-b"} = Enum.find(debug, &(&1["key"] == "paywall"))

      assert %{"key" => "new_onboarding", "value" => "on"} =
               build_conn()
               |> put_req_header("app-key", key.key)
               |> get("/api/v0/feature-flags/new_onboarding")
               |> json_response(200)

      assert %{"error" => "not_found"} =
               build_conn()
               |> put_req_header("app-key", key.key)
               |> get("/api/v0/feature-flags/hidden")
               |> json_response(404)

      assert %{"error" => "missing_app_key"} = build_conn() |> get("/api/v0/feature-flags") |> json_response(401)
    end

    test "a key only reads the flags of its own app and tenant", %{admin: admin, hidden: hidden, key: key} do
      {:ok, _} = Flags.save(admin, %{app_id: hidden.id, key: "other_app", value: "1"})
      b = TestTenants.b()
      app_b = app_fixture(b)
      {:ok, _} = Flags.save(admin_actor(b), %{app_id: app_b.id, key: "other_tenant", value: "1"})

      assert [] =
               build_conn() |> put_req_header("app-key", key.key) |> get("/api/v0/feature-flags") |> json_response(200)
    end
  end

  describe "live" do
    test "snapshot and session details respect app access", %{
      viewer: viewer,
      tenant: t,
      app: app,
      hidden: hidden,
      session: session
    } do
      actor = actor(t, viewer)
      live = Live.snapshot(actor, filters(app))
      assert live.events == 3
      assert live.sessions == 1
      assert live.active_sessions == 1
      assert length(live.per_minute) == 30
      assert Enum.sum(Enum.map(live.per_minute, & &1.events)) == 3
      assert [%{event_count: 3, session_id: ^session}] = live.recent_sessions
      refute Enum.any?(live.recent_events, &Map.has_key?(&1, :installation_id))

      assert %{events: [%{name: "ai_generation_completed", props: %{"duration_ms" => 100}} | _]} =
               Live.session(actor, app.id, session)

      assert Live.snapshot(actor, filters(hidden)) == nil
      assert Live.session(actor, hidden.id, session) == nil
    end

    test "the live tab renders and refreshes", %{conn: conn, tenant: t, viewer: viewer, app: app, session: session} do
      {:ok, view, _} = conn |> log_in_user(t, viewer) |> live("/usage?tab=live&app=#{app.id}")
      assert render_async(view, 10_000) =~ "ai_generation_completed"
      send(view.pid, :live_tick)
      assert render_async(view, 10_000) =~ String.slice(session, -8, 8)

      {:ok, view, _} =
        build_conn()
        |> log_in_user(t, viewer)
        |> live("/usage?tab=live&app=#{app.id}&session=#{session}&session_app=#{app.id}")

      assert render_async(view, 10_000) =~ "duration_ms=100"
    end
  end

  describe "raw export" do
    test "admins get every event as CSV or JSON Lines; others are refused", %{
      conn: conn,
      tenant: t,
      viewer: viewer,
      app: app
    } do
      admin_conn = log_in_user(conn, t, TestTenants.admin(t))
      csv = admin_conn |> get("/api/usage/export/raw?format=csv&app=#{app.id}") |> response(200)
      [header | rows] = csv |> String.trim_leading("﻿") |> String.split("\r\n", trim: true)
      assert header =~ "event_at,received_at,app_id,event_name"
      assert length(rows) == 3
      assert Enum.all?(rows, &(&1 =~ "install-24"))

      lines =
        build_conn()
        |> log_in_user(t, TestTenants.admin(t))
        |> get("/api/usage/export/raw?format=json&app=#{app.id}")
        |> response(200)
        |> String.split("\n", trim: true)
        |> Enum.map(&Jason.decode!/1)

      assert length(lines) == 3
      assert %{"props" => %{"duration_ms" => _}, "event_name" => "ai_generation_completed"} = hd(lines)

      assert build_conn() |> log_in_user(t, viewer) |> get("/api/usage/export/raw?format=csv") |> response(403)

      assert [%{event: "product_analytics.raw_exported"} | _] =
               ReviewRelay.Accounts.AuditLog
               |> Ash.Query.filter(event == "product_analytics.raw_exported")
               |> Ash.read!(ReviewRelay.Tenancy.system_opts(t.id))
    end
  end

  describe "REST and MCP" do
    test "events with numeric stats, builds, live", %{tenant: t, viewer: viewer, app: app} do
      token = api_token(t, viewer, ["usage:read", "analytics:read"])
      get = fn path -> build_conn() |> api_headers(t, token) |> get(path) |> json_response(200) end

      assert %{"data" => %{"numeric" => [%{"key" => "duration_ms", "median" => 200.0}]}} =
               get.("/api/v1/usage/events?appId=#{app.id}&event=ai_generation_completed")

      assert %{"data" => [_, _]} = get.("/api/v1/usage/versions?appId=#{app.id}&by=build")
      assert %{"data" => %{"events" => 3}} = get.("/api/v1/usage/live?appId=#{app.id}")

      result =
        build_conn()
        |> api_headers(t, token)
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/mcp",
          Jason.encode!(%{
            jsonrpc: "2.0",
            id: 1,
            method: "tools/call",
            params: %{name: "usage_live", arguments: %{appId: app.id}}
          })
        )
        |> json_response(200)

      assert %{"events" => 3} = result["result"]["structuredContent"]
    end
  end
end
