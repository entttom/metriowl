defmodule MetriOwl.ProductAnalytics.KeysPrivacyTest do
  use MetriOwl.DataCase, async: false

  import MetriOwl.Fixtures
  import MetriOwl.ProductAnalyticsFixtures

  alias MetriOwl.Insights.SQL
  alias MetriOwl.ProductAnalytics.{Features, Keys, Maintenance, Privacy, Signals}
  alias MetriOwl.{Repo, TestTenants}

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    %{tenant: tenant, app: app, admin: admin_actor(tenant)}
  end

  defp count(tenant, table) do
    SQL.run(tenant.id, fn -> Repo.query!("SELECT COUNT(*) FROM #{table}") |> SQL.scalar() end)
  end

  describe "keys" do
    test "format accepted by the Aptabase SDKs (three parts, region SH)", %{tenant: t, app: app} do
      key = key_fixture(t, app)
      assert [_a, "SH", random] = String.split(key.key, "-")
      assert String.length(random) == 24
      assert Keys.valid_format?(key.key)
      refute Keys.valid_format?("A-EU-0123456789")
    end

    test "only admins manage keys; editors and API tokens without usage:manage cannot", %{tenant: t, app: app} do
      editor = actor(t, user_fixture(t, %{role: "editor"}))
      assert {:error, %MetriOwl.UserError{}} = Keys.create(editor, %{app_id: app.id, platform: "ios"})
      assert Keys.list(editor) == []

      admin_user = TestTenants.admin(t)
      token_actor = %{actor(t, admin_user) | kind: :api_token, scopes: ["usage:read"]}
      assert {:error, _} = Keys.create(token_actor, %{app_id: app.id, platform: "ios"})
      assert Keys.list(token_actor) == []

      # an admin's token with the effective permission usage:manage (REST/MCP) may
      manage = %{token_actor | scopes: ["usage:read", "usage:manage"]}
      assert {:ok, key} = Keys.create(manage, %{app_id: app.id, platform: "ios"})
      assert [%{id: id}] = Keys.list(manage)
      assert id == key.id

      # an editor's token never, whatever it carries
      editor_token = %{editor | kind: :api_token, scopes: ["usage:manage"]}
      assert {:error, _} = Keys.revoke(editor_token, key.id)
    end

    test "an admin of tenant B cannot touch keys of tenant A", %{tenant: t, app: app} do
      key = key_fixture(t, app)
      admin_b = admin_actor(TestTenants.b())
      assert Keys.get(admin_b, key.id) == nil
      assert {:error, _} = Keys.revoke(admin_b, key.id)
      assert {:error, _} = Keys.create(admin_b, %{app_id: app.id, platform: "ios"})
    end

    test "validation of platform, label, grace period and limits", %{admin: admin, app: app} do
      assert {:error, _} = Keys.create(admin, %{app_id: app.id, platform: "symbian"})
      assert {:error, _} = Keys.create(admin, %{app_id: app.id, platform: "ios", label: String.duplicate("x", 81)})
      assert {:error, _} = Keys.create(admin, %{app_id: "unknown", platform: "ios"})
      {:ok, key} = Keys.create(admin, %{app_id: app.id, platform: "ios"})
      assert {:error, _} = Keys.rotate(admin, key.id, 400)
      assert {:error, _} = Keys.update(admin, key.id, %{telemetry_integration_id: "not-a-generic-source"})
    end

    test "maintenance removes directory rows of deleted keys", %{tenant: t, app: app} do
      key = key_fixture(t, app)
      assert {:ok, _} = MetriOwl.ProductAnalytics.Ingest.ingest(key.key, [swift_event("x")])
      SQL.run(t.id, fn -> Repo.query!("DELETE FROM pa_app_keys WHERE id = $1", [key.id]) end)
      Maintenance.run(t.id)
      assert {:error, :invalid_key} = Keys.resolve(key.key)
    end
  end

  describe "deletion on request" do
    test "erase_installation deletes events, sessions and installation of that id only", %{
      tenant: t,
      app: app,
      admin: admin
    } do
      key = key_fixture(t, app)
      session = swift_session_id()
      ingest!(key, [swift_event("a", session_id: session, props: %{"installation_id" => "install-gone"})])
      ingest!(key, [swift_event("b", session_id: session)])
      ingest!(key, [swift_event("c", props: %{"installation_id" => "install-keep"})])

      editor = actor(t, user_fixture(t, %{role: "editor"}))
      assert {:error, _} = Privacy.erase_installation(editor, app.id, "install-gone")
      assert {:error, _} = Privacy.erase_installation(admin, app.id, "a b")

      assert {:ok, %{events: 2, sessions: 1, installations: 1}} =
               Privacy.erase_installation(admin, app.id, "INSTALL-GONE")

      assert count(t, "pa_events") == 1
      assert count(t, "pa_installations") == 1
    end

    test "erase_app deletes raw and aggregated data of the app, keys stay", %{tenant: t, app: app, admin: admin} do
      key = key_fixture(t, app)
      ingest!(key, [swift_event("x", props: %{"installation_id" => "install-aaaa"})])
      Maintenance.run(t.id)
      assert count(t, "pa_daily_rollups") > 0

      assert {:ok, rows} = Privacy.erase_app(admin, app.id)
      assert rows > 0

      for table <- ~w(pa_events pa_sessions pa_installations pa_daily_rollups pa_daily_event_rollups),
          do: assert(count(t, table) == 0)

      assert count(t, "pa_app_keys") == 1
    end

    test "deleting the app deletes its analytics data", %{tenant: t, app: app} do
      key = key_fixture(t, app)
      ingest!(key, [swift_event("x", props: %{"installation_id" => "install-aaaa"})])
      Ash.destroy!(app, MetriOwl.Tenancy.system_opts(t.id))
      assert count(t, "pa_events") == 0
      assert count(t, "pa_app_keys") == 0
    end
  end

  describe "interfaces for other areas" do
    test "feature requests see the observed usage of linked features", %{tenant: t, app: app, admin: admin} do
      request =
        create!(t, MetriOwl.Intelligence.FeatureRequest, %{
          app_id: app.id,
          request_key: "absences",
          title: "Abwesenheiten erfassen",
          status: "shipped"
        })

      {:ok, _} =
        Features.save(admin, %{
          app_id: app.id,
          key: "absences",
          label: "Abwesenheiten",
          usage_events: "absence_created",
          feature_request_id: request.id
        })

      key = key_fixture(t, app)
      ingest!(key, [swift_event("feature_state", props: %{"installation_id" => "install-aaaa", "absences" => 1})])
      ingest!(key, [swift_event("absence_created", props: %{"installation_id" => "install-aaaa"})])

      usage = Signals.feature_request_usage_map(admin, [request.id])
      assert [%{key: "absences", enabled: 1, reporting: 1, usage_count: 1}] = usage[request.id]

      summary = Signals.app_summary(admin, app.id)
      assert summary.has_data
      assert [%{key: "absences", enabled: 1}] = summary.features

      viewer = user_fixture(t, %{role: "viewer", access_all_apps: false})
      assert Signals.feature_request_usage_map(actor(t, viewer), [request.id]) == %{}
    end
  end
end
