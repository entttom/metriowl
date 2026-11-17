defmodule ReviewRelay.Reviews.StoreAccountsTest do
  @moduledoc """
  Store accounts and Google Play apps: disabled accounts pause polling, a new package name starts with a baseline,
  Android-only apps are created under the App policies, Google errors of the connection test are explained and the
  stored response id of a Google Play review keeps its single `google:` prefix, and the App Store sync links an
  Android-only app case-insensitively.
  """
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.ReviewsFixtures

  alias ReviewRelay.Reviews.{AndroidApps, App, AppSettings, AppStore, Poller}

  setup do
    tenant = TestTenants.a()
    {:ok, tenant: tenant, admin: actor(tenant, TestTenants.admin(tenant))}
  end

  defp stub_google(status, body) do
    test_pid = self()

    Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
      cond do
        conn.host == "oauth2.googleapis.com" ->
          send(test_pid, {:google_call, conn.request_path})
          Req.Test.json(conn, %{access_token: "tok", expires_in: 3600})

        conn.host == "androidpublisher.googleapis.com" ->
          send(test_pid, {:google_call, conn.request_path})
          conn |> Plug.Conn.put_status(status) |> Req.Test.json(body)

        true ->
          Plug.Conn.send_resp(conn, 404, "")
      end
    end)
  end

  defp android_app(tenant, gp, attrs \\ %{}) do
    app_fixture(
      tenant,
      Map.merge(
        %{
          bundle_id: nil,
          google_play_connection_id: gp.id,
          google_package_name: "com.example.paused#{System.unique_integer([:positive])}",
          google_play_enabled: true
        },
        attrs
      )
    )
  end

  describe "polling" do
    test "the apps of a disabled Google Play account are paused: no call, no error", %{tenant: tenant} do
      gp = google_connection_fixture(tenant, %{enabled: false})
      app = android_app(tenant, gp)
      stub_google(200, %{reviews: []})

      assert {:ok, %{google_play: %{failed: 0}}} = Poller.poll_tenant(tenant.id)

      refute_received {:google_call, _}
      app = reload(tenant, app)
      assert is_nil(app.google_last_error) and is_nil(app.google_last_polled_at)
    end

    test "the apps of an enabled Google Play account are still polled", %{tenant: tenant} do
      gp = google_connection_fixture(tenant)
      app = android_app(tenant, gp)
      stub_google(200, %{reviews: []})

      assert {:ok, %{google_play: %{failed: 0}}} = Poller.poll_tenant(tenant.id)

      assert_received {:google_call, _}
      assert reload(tenant, app).google_last_polled_at
    end
  end

  describe "Google Play mapping (AppSettings.save_google_app/2)" do
    defp save(actor, app, gp, package, enabled \\ "1") do
      AppSettings.save_google_app(actor, %{
        "appId" => app.id,
        "googleConnectionId" => gp.id,
        "packageName" => package,
        "enabled" => enabled
      })
    end

    test "another package name starts with a baseline poll and drops the old error", %{tenant: tenant, admin: admin} do
      gp = google_connection_fixture(tenant)
      polled = DateTime.add(DateTime.utc_now(), -3600, :second)

      app =
        android_app(tenant, gp, %{
          google_package_name: "com.example.old",
          google_last_polled_at: polled,
          google_last_error: "Google Play 404: not found"
        })

      # Same package (other case) and a toggle: nothing to reset.
      assert {:ok, _} = save(admin, app, gp, "com.example.OLD", "")
      app = reload(tenant, app)
      assert app.google_last_polled_at == polled and app.google_last_error == "Google Play 404: not found"

      assert {:ok, _} = save(admin, app, gp, "com.example.new")
      app = reload(tenant, app)
      assert app.google_package_name == "com.example.new"
      assert is_nil(app.google_last_polled_at) and is_nil(app.google_last_error)
    end

    test "another account keeps the polling state but drops the old error", %{tenant: tenant, admin: admin} do
      gp = google_connection_fixture(tenant)
      other = google_connection_fixture(tenant, %{name: "Other"})
      polled = DateTime.add(DateTime.utc_now(), -3600, :second)

      app =
        android_app(tenant, gp, %{
          google_package_name: "com.example.same",
          google_last_polled_at: polled,
          google_last_error: "Google Play 403: denied"
        })

      assert {:ok, _} = save(admin, app, other, "com.example.same")
      app = reload(tenant, app)
      assert app.google_play_connection_id == other.id
      assert app.google_last_polled_at == polled and is_nil(app.google_last_error)
    end

    test "the connection test explains Google errors instead of a generic text", %{tenant: tenant, admin: admin} do
      gp = google_connection_fixture(tenant)
      params = %{"googleConnectionId" => gp.id, "packageName" => "com.example.test"}

      stub_google(403, %{error: %{code: 403, message: "The caller does not have permission"}})
      assert {:error, {de, en}, {_dde, den}} = AppSettings.test_google(admin, params)
      assert de == "Der Service-Account hat keinen Zugriff auf diese App."
      assert en == "The service account has no access to this app."
      assert den =~ "Users and permissions"

      stub_google(404, %{error: %{code: 404, message: "Package not found: com.example.test."}})

      assert {:error, {_, "Google Play knows no app with this package name."}, _} =
               AppSettings.test_google(admin, params)

      disabled = google_connection_fixture(tenant, %{enabled: false})

      assert {:error, {_, "The Google Play account is disabled or no longer exists."}, _} =
               AppSettings.test_google(admin, %{params | "googleConnectionId" => disabled.id})
    end
  end

  describe "AndroidApps.create/2" do
    test "only admins create Android-only apps (App policies)", %{tenant: tenant} do
      gp = google_connection_fixture(tenant)
      editor = actor(tenant, user_fixture(tenant, %{role: "editor"}))
      params = %{"name" => "Editor App", "packageName" => "com.example.editoronly", "googleConnectionId" => gp.id}

      assert {:error, %ReviewRelay.UserError{en: "Only admins may add apps from Google Play."}} =
               AndroidApps.create(editor, params)

      refute Enum.any?(all(tenant, App), &(&1.google_package_name == "com.example.editoronly"))
    end

    test "an admin of tenant B cannot use a Google Play account of tenant A", %{tenant: tenant} do
      gp = google_connection_fixture(tenant)
      b = TestTenants.b()
      admin_b = actor(b, TestTenants.admin(b))
      params = %{"name" => "Cross", "packageName" => "com.example.cross", "googleConnectionId" => gp.id}

      assert {:error, %ReviewRelay.UserError{}} = AndroidApps.create(admin_b, params)
      assert all(b, App) |> Enum.all?(&(&1.google_package_name != "com.example.cross"))
    end
  end

  test "the store response of a Google Play review keeps one google: prefix", %{tenant: tenant} do
    app = app_fixture(tenant)

    review =
      review_fixture(tenant, app, %{
        source: "google_play",
        apple_review_id: "google:gr-77",
        external_review_id: "gr-77",
        published_response_body: "Danke!"
      })

    assert {:ok, %{"id" => "google:gr-77", "attributes" => %{"state" => "PUBLISHED"}}} =
             AppStore.get_review_response(tenant.id, review)
  end

  test "the App Store sync links an Android-only app whose package name differs only in case", %{tenant: tenant} do
    connection = asc_connection_fixture(tenant)

    android =
      app_fixture(tenant, %{
        name: "Linked",
        bundle_id: nil,
        google_package_name: "com.example.linked",
        google_play_enabled: true
      })

    Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
      if conn.host == "api.appstoreconnect.apple.com" and conn.request_path == "/v1/apps" do
        Req.Test.json(conn, %{
          data: [%{id: "6400000001", attributes: %{name: "Linked", bundleId: "com.Example.Linked"}}],
          links: %{}
        })
      else
        Plug.Conn.send_resp(conn, 404, "")
      end
    end)

    assert {:ok, 1} = AppStore.sync_apps(tenant.id, connection.id)

    linked = reload(tenant, android)
    assert linked.connection_id == connection.id and linked.apple_id == "6400000001"
    assert linked.bundle_id == "com.Example.Linked"
    assert audit_exists?(tenant, "app.app_store_linked", android.id)
    assert Enum.count(all(tenant, App), &(&1.apple_id == "6400000001")) == 1
  end
end
