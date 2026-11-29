defmodule MetriOwlWeb.ProductAnalytics.UsageAdminAPITest do
  @moduledoc """
  Managing product analytics over REST and MCP (`MetriOwl.ProductAnalytics.APIOperations`): app keys (the key is
  returned exactly once), feature definitions, flags, settings and deletion with `confirm`, all with `usage:manage`
  and the admin role; and the own overview layout (`MetriOwl.ProductAnalytics.DashboardAPIOperations`) with
  `dashboards:write`.
  """
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.PublicFixtures
  import MetriOwl.ProductAnalyticsFixtures

  alias MetriOwl.Insights.SQL
  alias MetriOwl.ProductAnalytics.{AppKey, Config, DashboardLayout, Feature, FeatureFlag, Keys}
  alias MetriOwl.{Repo, Tenancy}

  # The machine endpoints are rate limited per IP (config/test.exs lifts the limits). A test elsewhere that deletes
  # that configuration instead of restoring it would let the requests of this module count against the defaults, so
  # the test values are in place during and after every test here.
  @test_limits [ip: 1_000_000, credential: 1_000_000, slack: 1_000_000]

  setup do
    previous = Application.get_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit) || @test_limits
    Application.put_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit, @test_limits)
    on_exit(fn -> Application.put_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit, previous) end)
  end

  setup do
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    app = app_fixture(tenant, name: "Usage API App")
    %{tenant: tenant, admin: admin, app: app, token: full_token(tenant, admin)}
  end

  defp call(tenant, token, method, path, body \\ nil) do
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

  defp mcp(tenant, token, name, arguments) do
    build_conn()
    |> api_headers(tenant, token)
    |> put_req_header("content-type", "application/json")
    |> post(
      "/api/mcp",
      Jason.encode!(%{jsonrpc: "2.0", id: 1, method: "tools/call", params: %{name: name, arguments: arguments}})
    )
    |> json_response(200)
  end

  defp sys(tenant), do: Tenancy.system_opts(tenant.id)

  defp count(tenant, table) do
    SQL.run(tenant.id, fn -> Repo.query!("SELECT COUNT(*) FROM #{table}") |> SQL.scalar() end)
  end

  describe "app keys" do
    test "create returns the key once; lists and later answers carry only the prefix", %{
      tenant: t,
      app: app,
      token: token
    } do
      assert %{"data" => created} =
               call(t, token, :post, "/v1/usage/keys", %{app_id: app.id, platform: "ios", label: "iPhone"})
               |> json_response(201)

      assert %{"appKey" => raw, "keyPrefix" => prefix, "status" => "active", "label" => "iPhone"} = created
      assert Keys.valid_format?(raw)
      assert String.starts_with?(raw, prefix) and String.length(prefix) < String.length(raw)
      assert Ash.get!(AppKey, created["id"], sys(t)).key == raw

      list = call(t, token, :get, "/v1/usage/keys") |> response(200)
      refute list =~ raw
      assert %{"data" => [%{"id" => id, "keyPrefix" => ^prefix, "rejections7d" => []}]} = Jason.decode!(list)
      assert id == created["id"]

      updated = call(t, token, :patch, "/v1/usage/keys/#{id}", %{label: "iPad", platform: "macos"}) |> response(200)
      refute updated =~ raw
      assert %{"data" => %{"label" => "iPad", "platform" => "macos"}} = Jason.decode!(updated)

      assert %{"data" => %{"status" => "disabled"}} =
               call(t, token, :post, "/v1/usage/keys/#{id}/disable", %{}) |> json_response(200)

      assert {:error, :key_disabled} = Keys.resolve(raw)

      assert %{"data" => %{"status" => "active"}} =
               call(t, token, :post, "/v1/usage/keys/#{id}/enable", %{}) |> json_response(200)

      assert {:ok, _} = Keys.resolve(raw)
    end

    test "rotate returns the new key once; the old one keeps working for the grace period", %{
      tenant: t,
      app: app,
      token: token
    } do
      old = key_fixture(t, app)

      body = call(t, token, :post, "/v1/usage/keys/#{old.id}/rotate", %{grace_days: 7}) |> response(201)
      assert %{"data" => %{"appKey" => new_raw, "id" => new_id, "replacesId" => old_id}} = Jason.decode!(body)
      refute body =~ old.key
      assert old_id == old.id and new_id != old.id
      assert {:ok, _} = Keys.resolve(new_raw)
      assert {:ok, _} = Keys.resolve(old.key)
      assert Ash.get!(AppKey, old.id, sys(t)).replaced_by_id == new_id

      listed = call(t, token, :get, "/v1/usage/keys") |> response(200)
      refute listed =~ new_raw
      refute listed =~ old.key

      assert %{"data" => %{"status" => "revoked"}} =
               call(t, token, :post, "/v1/usage/keys/#{new_id}/revoke", %{}) |> json_response(200)

      assert {:error, :invalid_key} = Keys.resolve(new_raw)

      assert %{"error" => "unprocessable"} =
               call(t, token, :post, "/v1/usage/keys/#{new_id}/rotate", %{grace_days: 0}) |> json_response(422)

      assert %{"error" => "validation_failed"} =
               call(t, token, :post, "/v1/usage/keys/#{old.id}/rotate", %{grace_days: 400}) |> json_response(422)

      assert call(t, token, :post, "/v1/usage/keys/#{Ecto.UUID.generate()}/disable", %{}) |> json_response(404)
    end

    test "needs usage:manage and the admin role; tenant B never sees or touches keys of A", %{
      tenant: t,
      app: app,
      admin: admin
    } do
      key = key_fixture(t, app)
      read_only = api_token(t, admin, ["usage:read"])

      assert %{"error" => "missing_permission", "missingPermissions" => ["usage:manage"]} =
               call(t, read_only, :get, "/v1/usage/keys") |> json_response(403)

      editor = user_fixture(t, role: "editor")
      editor_token = api_token(t, editor, ["usage:read", "usage:manage"])
      assert call(t, editor_token, :post, "/v1/usage/keys/#{key.id}/revoke", %{}) |> json_response(403)
      assert Ash.get!(AppKey, key.id, sys(t)).status == "active"

      b = TestTenants.b()
      b_token = full_token(b, TestTenants.admin(b))
      assert %{"data" => []} = call(b, b_token, :get, "/v1/usage/keys") |> json_response(200)
      assert call(b, b_token, :post, "/v1/usage/keys/#{key.id}/revoke", %{}) |> json_response(404)

      assert %{"error" => "unprocessable"} =
               call(b, b_token, :post, "/v1/usage/keys", %{app_id: app.id, platform: "ios"}) |> json_response(422)

      assert Ash.get!(AppKey, key.id, sys(t)).status == "active"
    end
  end

  describe "features, flags and settings" do
    test "feature definitions: create, update, list, delete", %{tenant: t, app: app, token: token} do
      assert %{"data" => %{"id" => id, "featureKey" => "dark_mode", "usageEvents" => ["theme_changed"]}} =
               call(t, token, :post, "/v1/usage/feature-definitions", %{
                 app_id: app.id,
                 feature_key: "dark_mode",
                 label: "Dark mode",
                 usage_events: ["theme_changed"]
               })
               |> json_response(201)

      assert %{"data" => %{"label" => "Dunkelmodus", "featureKey" => "dark_mode", "appId" => app_id}} =
               call(t, token, :patch, "/v1/usage/feature-definitions/#{id}", %{label: "Dunkelmodus"})
               |> json_response(200)

      assert app_id == app.id

      assert %{"data" => [%{"id" => ^id}]} = call(t, token, :get, "/v1/usage/feature-definitions") |> json_response(200)

      assert %{"error" => "unprocessable"} =
               call(t, token, :post, "/v1/usage/feature-definitions", %{feature_key: "Bad Key", label: "x"})
               |> json_response(422)

      assert %{"data" => %{"ok" => true}} =
               call(t, token, :delete, "/v1/usage/feature-definitions/#{id}") |> json_response(200)

      assert Ash.read!(Feature, sys(t)) == []
      assert call(t, token, :delete, "/v1/usage/feature-definitions/#{id}") |> json_response(404)
    end

    test "flags: create, update, list, delete; duplicates are refused", %{tenant: t, app: app, token: token} do
      assert %{"data" => %{"id" => id, "flagKey" => "new_onboarding", "enabled" => true, "environment" => ""}} =
               call(t, token, :post, "/v1/usage/flags", %{app_id: app.id, flag_key: "new_onboarding", value: "on"})
               |> json_response(201)

      assert %{"error" => "unprocessable"} =
               call(t, token, :post, "/v1/usage/flags", %{app_id: app.id, flag_key: "new_onboarding"})
               |> json_response(422)

      assert %{"data" => %{"enabled" => false, "value" => "on"}} =
               call(t, token, :patch, "/v1/usage/flags/#{id}", %{enabled: false}) |> json_response(200)

      refute Ash.get!(FeatureFlag, id, sys(t)).enabled

      assert %{"data" => [%{"id" => ^id}]} =
               call(t, token, :get, "/v1/usage/flags?app_id=#{app.id}") |> json_response(200)

      assert %{"data" => %{"ok" => true}} = call(t, token, :delete, "/v1/usage/flags/#{id}") |> json_response(200)
      assert Ash.read!(FeatureFlag, sys(t)) == []
    end

    test "settings: read and change; out-of-range values are refused", %{tenant: t, token: token} do
      assert %{"data" => %{"rawRetentionDays" => 180, "geoMode" => _}} =
               call(t, token, :get, "/v1/usage/settings") |> json_response(200)

      assert %{"data" => %{"rawRetentionDays" => 90, "storeDebugEvents" => false, "geoEnabled" => false}} =
               call(t, token, :patch, "/v1/usage/settings", %{raw_retention_days: 90, store_debug_events: false})
               |> json_response(200)

      assert %{raw_retention_days: 90, store_debug_events: false} = Config.get(t.id)

      assert %{"error" => "unprocessable"} =
               call(t, token, :patch, "/v1/usage/settings", %{aggregate_retention_days: 100}) |> json_response(422)

      assert Config.get(t.id).aggregate_retention_days == 0
    end
  end

  describe "deletion on request" do
    test "erasing app data needs confirm with the app id, otherwise nothing is deleted", %{
      tenant: t,
      app: app,
      token: token
    } do
      key = key_fixture(t, app)
      ingest!(key, [swift_event("x", props: %{"installation_id" => "install-aaaa"})])
      assert count(t, "pa_events") == 1

      for body <- [%{}, %{confirm: "wrong"}] do
        assert %{"error" => "unprocessable", "detail" => detail} =
                 call(t, token, :post, "/v1/usage/apps/#{app.id}/erase", body) |> json_response(422)

        assert detail =~ "Nothing was deleted"
      end

      assert count(t, "pa_events") == 1

      assert %{"data" => %{"rows" => rows}} =
               call(t, token, :post, "/v1/usage/apps/#{app.id}/erase", %{confirm: app.id}) |> json_response(200)

      assert rows > 0
      assert count(t, "pa_events") == 0
      assert count(t, "pa_app_keys") == 1
    end

    test "erasing one installation needs confirm too", %{tenant: t, app: app, token: token} do
      key = key_fixture(t, app)
      ingest!(key, [swift_event("a", props: %{"installation_id" => "install-gone"})])
      ingest!(key, [swift_event("b", props: %{"installation_id" => "install-keep"})])

      path = "/v1/usage/apps/#{app.id}/installations/install-gone/erase"
      assert call(t, token, :post, path, %{}) |> json_response(422)
      assert count(t, "pa_events") == 2

      assert %{"data" => %{"events" => 1, "installations" => 1}} =
               call(t, token, :post, path, %{confirm: app.id}) |> json_response(200)

      assert count(t, "pa_events") == 1
    end

    test "tenant B cannot erase data of an app of A", %{tenant: t, app: app} do
      key = key_fixture(t, app)
      ingest!(key, [swift_event("x", props: %{"installation_id" => "install-aaaa"})])
      b = TestTenants.b()
      b_token = full_token(b, TestTenants.admin(b))

      assert call(b, b_token, :post, "/v1/usage/apps/#{app.id}/erase", %{confirm: app.id}) |> json_response(422)
      assert count(t, "pa_events") == 1
    end
  end

  describe "own overview layout (dashboards:write)" do
    test "belongs to the token's user and is what the web shows them", %{tenant: t, admin: admin} do
      viewer = user_fixture(t, role: "viewer")
      token = api_token(t, viewer, ["dashboards:write"])

      assert %{"data" => %{"blocks" => blocks, "events" => []}} =
               call(t, token, :get, "/v1/usage/dashboard/layout") |> json_response(200)

      assert length(blocks) == length(DashboardLayout.ids())

      assert %{"data" => %{"blocks" => [%{"id" => "countries", "width" => "full", "collapsed" => true} | _]}} =
               call(t, token, :put, "/v1/usage/dashboard/layout", %{
                 blocks: [%{id: "countries", width: "full", collapsed: true}, %{id: "nope"}]
               })
               |> json_response(200)

      assert %{"data" => %{"events" => ["signup", "purchase"]}} =
               call(t, token, :put, "/v1/usage/dashboard/layout/events", %{events: ["signup", "purchase", "signup"]})
               |> json_response(200)

      web_layout = DashboardLayout.get(actor(t, viewer))
      assert hd(web_layout).id == "countries"
      assert DashboardLayout.events(web_layout) == ["signup", "purchase"]

      # another user's layout is untouched
      assert DashboardLayout.get(actor(t, admin)) == DashboardLayout.default()

      assert %{"data" => %{"events" => []}} =
               call(t, token, :post, "/v1/usage/dashboard/layout/reset", %{}) |> json_response(200)

      assert DashboardLayout.get(actor(t, viewer)) == DashboardLayout.default()

      no_scope = api_token(t, viewer, ["usage:read"])
      assert call(t, no_scope, :get, "/v1/usage/dashboard/layout") |> json_response(403)
    end
  end

  describe "MCP" do
    test "key tools: the key once, missing permission refused", %{tenant: t, app: app, admin: admin, token: token} do
      created = mcp(t, token, "usage_key_create", %{app_id: app.id, platform: "android"})
      assert %{"appKey" => raw} = created["result"]["structuredContent"]["data"]

      listed = mcp(t, token, "usage_keys_list", %{})
      refute Jason.encode!(listed) =~ raw

      read_only = api_token(t, admin, ["analytics:read", "usage:read"])
      denied = mcp(t, read_only, "usage_app_data_erase", %{app_id: app.id, confirm: app.id})
      assert denied["error"]["code"] == -32_001

      unconfirmed = mcp(t, token, "usage_app_data_erase", %{app_id: app.id})
      assert unconfirmed["result"]["isError"] == true
    end
  end
end
