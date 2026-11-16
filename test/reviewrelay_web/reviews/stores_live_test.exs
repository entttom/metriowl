defmodule ReviewRelayWeb.StoresLiveTest do
  @moduledoc """
  Store accounts: the hub `/stores` (cards, app matrix, filters for many accounts), the account page
  `/stores/:store/:id` (checklist, access, apps, sales), the wizard `/stores/new`, the redirects of the former pages
  and the "Stores" section of an app.
  """
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.ReviewsFixtures
  import ReviewRelay.SalesFixtures, only: [source_fixture: 2, user_with_role: 2]

  alias ReviewRelay.Reviews.{App, AppStoreConnection}
  alias ReviewRelayWeb.StoresLive.Data

  require Ash.Query

  setup %{conn: conn} do
    ReviewRelay.ReviewsFakes.install()
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    {:ok, conn: log_in_user(conn, tenant, admin), tenant: tenant, admin: admin}
  end

  defp back_link?(html, path), do: html =~ ~r/<a[^>]*href="#{Regex.escape(path)}"[^>]*data-nav-transition="back"/

  defp admin_actor(tenant), do: actor(tenant, TestTenants.admin(tenant))

  defp apps_of(tenant, connection_id) do
    App
    |> Ash.Query.filter(connection_id == ^connection_id)
    |> Ash.read!(ReviewRelay.Tenancy.system_opts(tenant.id))
  end

  # App Store Connect: GET /v1/apps answers with one app (test and sync use the same endpoint).
  defp stub_apple_apps(status \\ 200) do
    Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
      cond do
        status != 200 ->
          Plug.Conn.send_resp(conn, status, ~s({"errors":[{"status":"#{status}","code":"NOT_AUTHORIZED"}]}))

        conn.request_path == "/v1/apps" ->
          Req.Test.json(conn, %{
            data: [
              %{
                id: "1234567890",
                type: "apps",
                attributes: %{name: "Wizard App", bundleId: "com.example.wizard", primaryLocale: "de-DE"}
              }
            ],
            links: %{}
          })

        true ->
          Plug.Conn.send_resp(conn, 404, "")
      end
    end)
  end

  describe "hub /stores" do
    test "lists apps imported twice through two keys of one team and merges them into the sales account's copy", %{
      conn: conn,
      tenant: tenant
    } do
      reviews_key = asc_connection_fixture(tenant, %{name: "App Store Connect"})
      finance_key = asc_connection_fixture(tenant, %{name: "Finanzen Apple", key_id: "KEY456"})
      source_fixture(tenant, %{connection_id: finance_key.id})
      a = app_fixture(tenant, %{name: "Hitze-V", connection_id: reviews_key.id, apple_id: "100"})
      b = app_fixture(tenant, %{name: "Hitze-V", connection_id: finance_key.id, apple_id: "100"})
      review = review_fixture(tenant, a)

      {:ok, view, html} = live(conn, ~p"/stores")
      assert html =~ "Doppelte Apps"
      assert view |> element("#store-duplicates-names") |> render() =~ "Hitze-V"

      html = view |> element("#store-duplicates-merge") |> render_click()
      assert html =~ "1 doppelte App(s) wurden zusammengeführt"
      refute has_element?(view, "#store-duplicates")
      refute has_element?(view, "#store-app-#{a.id}")
      assert has_element?(view, "#store-app-#{b.id}")
      assert reload(tenant, review).app_id == b.id
    end

    test "without accounts it invites to connect the first one", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/stores")
      assert html =~ "Verbinde dein erstes Konto"
      assert html =~ ~s(href="/stores/new")
    end

    test "shows Apple and Google accounts as cards and every app with one cell per feature", %{
      conn: conn,
      tenant: tenant
    } do
      asc = asc_connection_fixture(tenant, %{name: "Firma Apple"})
      gp = google_connection_fixture(tenant, %{name: "Firma Google"})

      app =
        app_fixture(tenant, %{
          name: "Beide",
          connection_id: asc.id,
          apple_id: "111",
          google_play_connection_id: gp.id,
          google_package_name: "com.example.beide",
          google_play_enabled: true,
          google_last_error: "403"
        })

      {:ok, view, html} = live(conn, ~p"/stores")
      assert html =~ ~s(href="/stores/apple/#{asc.id}")
      assert html =~ ~s(href="/stores/google/#{gp.id}")

      row = view |> element("#store-app-#{app.id}") |> render()
      assert row =~ ~s(data-cell="app_store" data-state="pending")
      assert row =~ ~s(data-cell="google_play" data-state="error")
      assert row =~ ~s(data-cell="sales" data-state="optional")
      # the Google account card counts the failing app as a problem
      assert view |> element("#store-account-google-#{gp.id}") |> render() =~ "1 Problem"
    end

    test "search, store filter, problems filter and grouping live in the URL (many accounts)", %{
      conn: conn,
      tenant: tenant
    } do
      a = asc_connection_fixture(tenant, %{name: "Kunde Alpha"})
      b = asc_connection_fixture(tenant, %{name: "Kunde Beta", last_error: "App Store Connect 401"})
      g = google_connection_fixture(tenant, %{name: "Kunde Gamma"})
      alpha = app_fixture(tenant, %{name: "Alpha App", connection_id: a.id, apple_id: "1"})
      beta = app_fixture(tenant, %{name: "Beta App", connection_id: b.id, apple_id: "2"})

      gamma =
        app_fixture(tenant, %{
          name: "Gamma App",
          bundle_id: nil,
          google_play_connection_id: g.id,
          google_package_name: "com.example.gamma",
          google_play_enabled: true
        })

      {:ok, view, _html} = live(conn, ~p"/stores")

      view |> form("#stores-filter", %{q: "beta"}) |> render_change()
      assert_patched(view, "/stores?q=beta")
      html = render(view)
      assert html =~ "store-app-#{beta.id}"
      refute html =~ "store-app-#{alpha.id}"
      refute html =~ "store-account-apple-#{a.id}"

      {:ok, view, _html} = live(conn, ~p"/stores?store=google")
      html = render(view)
      assert html =~ "store-account-google-#{g.id}"
      refute html =~ "store-account-apple-#{a.id}"
      assert html =~ "store-app-#{gamma.id}"
      refute html =~ "store-app-#{alpha.id}"

      {:ok, view, _html} = live(conn, ~p"/stores?show=problems")
      html = render(view)
      assert html =~ "store-account-apple-#{b.id}"
      refute html =~ "store-account-apple-#{a.id}"

      {:ok, view, _html} = live(conn, ~p"/stores?group=account")
      html = render(view)
      assert html =~ "stGroupRow"
      assert html =~ ~r/href="\/stores\/apple\/#{a.id}"[^>]*>Kunde Alpha</
      assert html =~ ~r/href="\/stores\/google\/#{g.id}"[^>]*>Kunde Gamma</
    end

    test "only admins reach the store pages", %{conn: conn, tenant: tenant} do
      editor = user_with_role(tenant, "editor")
      conn = log_in_user(conn, tenant, editor)
      assert {:error, {_kind, %{to: _}}} = live(conn, ~p"/stores")
    end
  end

  describe "account page /stores/:store/:id" do
    test "checklist names what works and what is missing, with the fix", %{conn: conn, tenant: tenant} do
      asc = asc_connection_fixture(tenant, %{name: "Firma", last_error: "App Store Connect 401"})

      {:ok, view, html} = live(conn, ~p"/stores/apple/#{asc.id}")
      assert back_link?(html, "/stores")
      checks = view |> element("#store-checks") |> render()
      assert checks =~ ~s(data-check="access" data-state="error")
      assert checks =~ ~s(data-check="apps" data-state="todo")
      assert checks =~ ~s(data-check="sales" data-state="optional")
      assert checks =~ ~s(href="/stores/apple/#{asc.id}?tab=access")
    end

    test "a sales source the key may not read shows the missing role", %{conn: conn, tenant: tenant} do
      asc = asc_connection_fixture(tenant)
      app_fixture(tenant, %{connection_id: asc.id, apple_id: "9"})

      source_fixture(tenant, %{
        connection_id: asc.id,
        capabilities_json: Jason.encode!(%{"sales" => "forbidden", "finance" => "ok"}),
        finance_enabled: true
      })

      {:ok, view, _html} = live(conn, ~p"/stores/apple/#{asc.id}")
      checks = view |> element("#store-checks") |> render()
      assert checks =~ ~s(data-check="sales" data-state="error")
      assert checks =~ "Rolle „Sales“"

      {:ok, _view, html} = live(conn, ~p"/stores/apple/#{asc.id}?tab=sales")
      assert html =~ "Berechtigung fehlt"
      assert html =~ "Benutzer und Zugriff"
    end

    test "another tenant's or an unknown account is not found", %{conn: conn} do
      other = asc_connection_fixture(TestTenants.b())
      gp_other = google_connection_fixture(TestTenants.b())

      for path <- [
            "/stores/apple/#{other.id}",
            "/stores/google/#{gp_other.id}",
            "/stores/apple/unknown",
            "/stores/other/#{other.id}"
          ] do
        assert_raise ReviewRelayWeb.ReviewsLive.NotFoundError, fn -> live(conn, path) end
      end
    end

    test "access: save needs a step-up; test again clears or stores the error", %{conn: conn, tenant: tenant} do
      asc = asc_connection_fixture(tenant, %{name: "Firma", last_error: "old"})
      {:ok, view, _html} = live(conn, ~p"/stores/apple/#{asc.id}?tab=access")

      html = view |> form("#connection-form-#{asc.id}", %{name: "Firma 2"}) |> render_submit()
      refute html =~ "wurde gespeichert"
      assert Ash.get!(AppStoreConnection, asc.id, ReviewRelay.Tenancy.system_opts(tenant.id)).name == "Firma"

      html =
        view
        |> form("#connection-form-#{asc.id}", %{name: "Firma 2", stepUpPassword: TestTenants.password()})
        |> render_submit()

      assert html =~ "Verbindung „Firma 2“ wurde gespeichert."

      stub_apple_apps()
      html = view |> element("#store-test") |> render_click()
      assert html =~ "funktioniert"
      assert is_nil(Ash.get!(AppStoreConnection, asc.id, ReviewRelay.Tenancy.system_opts(tenant.id)).last_error)

      stub_apple_apps(401)
      view |> element("#store-test") |> render_click()
      refute is_nil(Ash.get!(AppStoreConnection, asc.id, ReviewRelay.Tenancy.system_opts(tenant.id)).last_error)
    end

    test "remove: blocked with the names of the apps that still use it, then allowed", %{
      conn: conn,
      tenant: tenant
    } do
      asc = asc_connection_fixture(tenant, %{name: "Firma"})
      app = app_fixture(tenant, %{name: "Hängt dran", connection_id: asc.id, apple_id: "5"})

      {:ok, _view, html} = live(conn, ~p"/stores/apple/#{asc.id}?tab=access")
      assert html =~ "Hängt dran"
      refute html =~ ~s(phx-click="delete")

      Ash.destroy!(app, ReviewRelay.Tenancy.system_opts(tenant.id))
      {:ok, view, _html} = live(conn, ~p"/stores/apple/#{asc.id}?tab=access")

      {:ok, _view, html} =
        view
        |> element("#connection-delete button")
        |> render_click()
        |> follow_redirect(conn, ~p"/stores")

      assert html =~ "wurde gelöscht"
      refute html =~ "/stores/apple/#{asc.id}"
    end

    test "apps: fetch apps from App Store Connect", %{conn: conn, tenant: tenant} do
      asc = asc_connection_fixture(tenant)
      stub_apple_apps()

      {:ok, view, _html} = live(conn, ~p"/stores/apple/#{asc.id}?tab=apps")
      html = view |> element("#store-sync") |> render_click()
      assert html =~ "Wizard App"
      assert [%{bundle_id: "com.example.wizard"}] = apps_of(tenant, asc.id)
    end

    test "sales: connect the account's sales data with the vendor number only", %{conn: conn, tenant: tenant} do
      asc = asc_connection_fixture(tenant, %{name: "Firma"})
      {:ok, view, html} = live(conn, ~p"/stores/apple/#{asc.id}?tab=sales")
      assert html =~ "Welche Rolle braucht der API-Schlüssel?"

      view |> form("#connect-source", %{vendor_number: "12"}) |> render_submit()
      assert ReviewRelay.Sales.Sources.list(admin_actor(tenant)) == []

      html = view |> form("#connect-source", %{vendor_number: "87654321"}) |> render_submit()
      assert html =~ ~s(id="source-)

      assert [%{connection_id: connection_id, vendor_number: "87654321"}] =
               ReviewRelay.Sales.Sources.list(admin_actor(tenant))

      assert connection_id == asc.id
    end

    test "Google: apps tab offers discovery and the merge of this account's Android-only apps", %{
      conn: conn,
      tenant: tenant
    } do
      gp = google_connection_fixture(tenant, %{name: "Konto"})
      ios = app_fixture(tenant, %{name: "Kochbuch", bundle_id: "com.example.kochbuch", apple_id: "77"})

      android =
        app_fixture(tenant, %{
          name: "Kochbuch",
          bundle_id: nil,
          google_play_connection_id: gp.id,
          google_package_name: "com.example.kochbuch",
          google_play_enabled: true
        })

      {:ok, view, html} = live(conn, ~p"/stores/google/#{gp.id}?tab=apps")
      assert html =~ ~s(id="gp-discover-button")
      assert html =~ "merge-suggestion-#{android.id}"

      view
      |> element("#merge-suggestion-#{android.id} button", "Zusammenführen")
      |> render_click()

      refute Enum.any?(ReviewRelay.Reviews.AppSettings.apps(admin_actor(tenant)), &(&1.id == android.id))
      merged = Ash.get!(App, ios.id, ReviewRelay.Tenancy.system_opts(tenant.id))
      assert merged.google_package_name == "com.example.kochbuch"
    end
  end

  describe "wizard /stores/new" do
    test "asks for the store first", %{conn: conn} do
      {:ok, view, html} = live(conn, ~p"/stores/new")
      assert html =~ ~s(id="choose-apple")
      assert html =~ ~s(id="choose-google")

      html = view |> element("#choose-apple") |> render_click()
      assert_patched(view, "/stores/new?store=apple")
      assert html =~ ~s(id="store-connect-form")
    end

    test "App Store: connect, test and fetch the apps in one go", %{conn: conn, tenant: tenant} do
      stub_apple_apps()
      {:ok, view, _html} = live(conn, ~p"/stores/new?store=apple")

      params = %{
        name: "Neu",
        keyType: "team",
        keyId: "ABCDEFGHIJ",
        issuerId: "issuer",
        privateKey: ec_private_key_pem(),
        stepUpPassword: TestTenants.password()
      }

      {:error, {:live_redirect, %{to: to}}} = view |> form("#store-connect-form", params) |> render_submit()

      [connection] = ReviewRelay.Reviews.Connections.list(admin_actor(tenant))
      assert to == "/stores/apple/#{connection.id}?welcome=1"
      assert [%{name: "Wizard App"}] = apps_of(tenant, connection.id)

      {:ok, _view, html} = live(conn, to)
      assert html =~ "Konto verbunden."
    end

    test "App Store: rejected credentials keep the form and store nothing", %{conn: conn, tenant: tenant} do
      stub_apple_apps(401)
      {:ok, view, _html} = live(conn, ~p"/stores/new?store=apple")

      html =
        view
        |> form("#store-connect-form", %{
          name: "Neu",
          keyId: "ABCDEFGHIJ",
          issuerId: "issuer",
          privateKey: ec_private_key_pem(),
          stepUpPassword: TestTenants.password()
        })
        |> render_submit()

      assert html =~ "nicht gespeichert"
      assert ReviewRelay.Reviews.Connections.list(admin_actor(tenant)) == []
    end

    test "credentials need a step-up", %{conn: conn, tenant: tenant} do
      {:ok, view, _html} = live(conn, ~p"/stores/new?store=google")

      view
      |> form("#store-connect-form", %{name: "G", serviceAccountJson: "{}"})
      |> render_submit()

      assert ReviewRelay.Reviews.AppSettings.google_connections(admin_actor(tenant)) == []
    end
  end

  describe "former pages" do
    test "redirect permanently to the store pages", %{conn: conn} do
      for {from, to} <- [
            {"/connections", "/stores?store=apple"},
            {"/connections/abc", "/stores/apple/abc?tab=access"},
            {"/settings/google-play", "/stores?store=google"},
            {"/settings/google-play/connections/abc", "/stores/google/abc?tab=access"},
            {"/settings/google-play/apps/abc", "/apps/abc#stores"},
            {"/settings/sales", "/stores"}
          ] do
        conn = get(conn, from)
        assert conn.status == 308
        assert redirected_to(conn, 308) == to
      end
    end
  end

  describe "app page section Stores" do
    test "maps the Google Play package and shows a disabled account as paused", %{conn: conn, tenant: tenant} do
      gp = google_connection_fixture(tenant, %{name: "Konto", enabled: false})
      app = app_fixture(tenant, %{name: "Meine App"})

      {:ok, view, html} = live(conn, ~p"/apps/#{app.id}")
      assert html =~ ~s(id="stores")

      view
      |> form("#gp-app-form-#{app.id}", %{
        googleConnectionId: gp.id,
        packageName: "com.example.meine",
        enabled: "1"
      })
      |> render_submit(%{intent: "save"})

      app = Ash.get!(App, app.id, ReviewRelay.Tenancy.system_opts(tenant.id))
      assert app.google_package_name == "com.example.meine"

      Ash.Changeset.for_update(app, :update, %{google_last_error: "403"})
      |> Ash.update!(ReviewRelay.Tenancy.system_opts(tenant.id))

      {:ok, view, _html} = live(conn, ~p"/apps/#{app.id}")
      assert view |> element("#gp-app-form-#{app.id} .stAppStoreHead") |> render() =~ "Pausiert"
    end
  end

  describe "view model" do
    test "a disabled account switches its apps off instead of reporting old errors" do
      app = %App{connection_id: "c", last_error: "boom", enabled: true}
      assert Data.account_app_state(%{store: :apple, enabled: true}, app) == :error
      assert Data.account_app_state(%{store: :apple, enabled: false}, app) == :off
      assert Data.account_app_state(%{store: :apple, enabled: false}, %App{connection_id: nil}) == :none
    end
  end
end
