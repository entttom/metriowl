defmodule MetriOwl.Reviews.StoreAdminChecksTest do
  @moduledoc """
  The admin rule of the pages `/apps` and `/stores` (live session `tenant_admin`) lives in the domain functions too,
  so REST, MCP and every other caller meet it: viewers and editors get the admin message and nothing changes;
  admins pass. Covers `AppSettings`, `Connections`, `AndroidApps.discover/2` and `Poller.request_poll/1`.
  """
  use MetriOwl.DataCase, async: false
  use Oban.Testing, repo: MetriOwl.Repo

  import MetriOwl.ReviewsFixtures

  alias MetriOwl.Reviews.{AndroidApps, AppSettings, AppStoreConnection, Connections, GooglePlayConnection, Poller}
  alias MetriOwl.UserError

  @apps_en "Only admins may manage apps and store accounts."
  @stores_en "Only admins may manage store connections."

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant, tone: "friendly")
    gp = google_connection_fixture(tenant)
    asc = asc_connection_fixture(tenant, name: "ASC")

    %{
      tenant: tenant,
      app: app,
      gp: gp,
      asc: asc,
      admin: actor(tenant, TestTenants.admin(tenant)),
      editor: actor(tenant, user_fixture(tenant, role: "editor")),
      viewer: actor(tenant, user_fixture(tenant, role: "viewer"))
    }
  end

  for role <- [:viewer, :editor] do
    test "#{role}s cannot change app settings or Google Play accounts", %{tenant: t, app: app, gp: gp} = ctx do
      actor = ctx[unquote(role)]

      assert {:error, {_, @apps_en}, nil} = AppSettings.update_app(actor, %{"appId" => app.id, "tone" => "x"})

      assert {:error, {_, @apps_en}, nil} =
               AppSettings.save_google_app(actor, %{
                 "appId" => app.id,
                 "googleConnectionId" => gp.id,
                 "packageName" => "com.example.x"
               })

      assert {:error, {_, @apps_en}, nil} =
               AppSettings.test_google(actor, %{"googleConnectionId" => gp.id, "packageName" => "com.example.x"})

      assert {:error, {_, @apps_en}, nil} =
               AppSettings.create_google_connection(actor, %{"name" => "N", "serviceAccountJson" => "{}"})

      assert {:error, {_, @apps_en}, nil} =
               AppSettings.save_google_connection(actor, %{"connectionId" => gp.id, "name" => "Renamed"})

      assert {:error, {_, @apps_en}, nil} = AppSettings.delete_google_connection(actor, gp.id)

      assert {:error, %UserError{en: "Only admins may add apps from Google Play."}} =
               AndroidApps.discover(actor, gp.id)

      stored = reload(t, app)
      assert stored.tone == "friendly" and is_nil(stored.google_package_name)
      assert [%{name: "GP"}] = all(t, GooglePlayConnection)
    end

    test "#{role}s cannot manage App Store Connect accounts or start a poll", %{tenant: t, asc: asc} = ctx do
      actor = ctx[unquote(role)]
      params = %{"name" => "N", "keyId" => "K", "issuerId" => "I", "privateKey" => ec_private_key_pem()}

      assert {:error, {_, @stores_en}, nil} = Connections.create_connection(actor, params)
      assert {:error, {_, @stores_en}, nil} = Connections.create(actor, params)

      assert {:error, {_, @stores_en}, nil} =
               Connections.update(actor, Map.merge(params, %{"connectionId" => asc.id}))

      assert {:error, {_, @stores_en}, nil} = Connections.test(actor, asc.id)
      assert {:error, {_, @stores_en}, nil} = Connections.sync(actor, asc.id)
      assert {:error, {_, @stores_en}, nil} = Connections.delete(actor, asc.id)
      assert is_nil(Connections.fetch(actor, asc.id))

      assert {:error, %UserError{en: "Only admins may fetch reviews."}} = Poller.request_poll(actor)
      refute_enqueued(worker: MetriOwl.Workers.StorePoll)

      assert [%{name: "ASC"}] = all(t, AppStoreConnection)
    end
  end

  test "admins pass the checks", %{tenant: t, app: app, gp: gp, asc: asc, admin: admin} do
    assert {:ok, _} = AppSettings.update_app(admin, %{"appId" => app.id, "tone" => "formal", "enabled" => "1"})
    assert reload(t, app).tone == "formal"

    assert AppSettings.app(admin, app.id).id == app.id
    assert AppSettings.google_connection(admin, gp.id).id == gp.id
    assert Connections.fetch(admin, asc.id).id == asc.id

    Req.Test.stub(MetriOwl.ExternalHTTP, fn conn -> Req.Test.json(conn, %{data: []}) end)
    assert {:ok, _} = Connections.test(admin, asc.id)

    assert {:ok, %{queued: true, already_queued: false}} = Poller.request_poll(admin)
    assert_enqueued(worker: MetriOwl.Workers.StorePoll, args: %{tenant_id: t.id})
  end

  test "non-admins read only the apps they may see, never accounts", %{tenant: t, app: app, gp: gp, viewer: viewer} do
    assert AppSettings.app(viewer, app.id).id == app.id
    assert is_nil(AppSettings.google_connection(viewer, gp.id))

    restricted = user_fixture(t, role: "viewer", access_all_apps: false)
    assert is_nil(AppSettings.app(actor(t, restricted), app.id))

    b = TestTenants.b()
    assert is_nil(AppSettings.app(actor(b, TestTenants.admin(b)), app.id))
  end
end
