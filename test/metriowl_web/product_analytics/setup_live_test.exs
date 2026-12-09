defmodule MetriOwlWeb.ProductAnalytics.SetupLiveTest do
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.ProductAnalyticsFixtures

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant, %{name: "Timai"})
    ios = key_fixture(tenant, app, platform: "ios", label: "prod")
    android = key_fixture(tenant, app, platform: "android")
    %{tenant: tenant, app: app, ios: ios, android: android}
  end

  test "admins see the guide with this host and a real key per platform", %{
    conn: conn,
    tenant: t,
    ios: ios,
    android: android
  } do
    conn = log_in_user(conn, t, TestTenants.admin(t))

    {:ok, view, html} = live(conn, "/usage/setup")
    assert html =~ "https://github.com/entttom/metriowl-swift"
    assert html =~ "https://github.com/entttom/metriowl-swift&quot;, from: &quot;0.1.1&quot;"
    assert html =~ "import MetriOwl"
    assert html =~ "MetriOwl.shared.initialize"
    assert html =~ "MetriOwlSupportUI"
    assert html =~ ~s(href="/settings/in-app-support")
    assert html =~ ios.key
    assert html =~ MetriOwlWeb.PublicURL.base_url()
    assert html =~ "feature_state"
    assert html =~ "trackError"
    refute html =~ android.key

    html = view |> element("a", "Android") |> render_click()
    assert html =~ "com.github.entttom.metriowl-kotlin:metriowl:0.1.1"
    assert html =~ "com.metriowl.sdk.MetriOwl"
    assert html =~ "MetriOwl.instance.initialize"
    assert html =~ "jitpack"
    assert html =~ android.key

    {:ok, _view, html} = live(conn, "/usage/setup?platform=macos")
    assert html =~ "Outgoing Connections"
    assert html =~ "/settings/usage#usage-keys"
  end

  test "the Aptabase SDK stays available as a clearly secondary alternative", %{conn: conn, tenant: t} do
    conn = log_in_user(conn, t, TestTenants.admin(t))

    {:ok, _view, html} = live(conn, "/usage/setup")
    assert html =~ "Alternative: das Aptabase-SDK"
    assert html =~ "https://github.com/aptabase/aptabase-swift"
    assert html =~ "InstallationID"
    assert html =~ "import Aptabase"

    assert html |> :binary.split("MetriOwl.shared.initialize") |> hd() |> String.length() <
             html |> :binary.split("Aptabase.shared.initialize") |> hd() |> String.length()

    {:ok, _view, html} = live(conn, "/usage/setup?platform=android")
    assert html =~ "com.github.aptabase:aptabase-kotlin:0.1.0"
    assert html =~ "InstallationId"
  end

  test "web and other SDKs", %{conn: conn, tenant: t, app: app} do
    web = key_fixture(t, app, platform: "web")
    conn = log_in_user(conn, t, TestTenants.admin(t))

    {:ok, _view, html} = live(conn, "/usage/setup?platform=web")
    assert html =~ "npm install @aptabase/web"
    assert html =~ web.key

    {:ok, _view, html} = live(conn, "/usage/setup?platform=other")
    assert html =~ "aptabase_flutter" and html =~ "aptabase-maui"
  end

  test "non-admins get the guide without keys", %{conn: conn, tenant: t, ios: ios} do
    viewer = user_fixture(t, %{role: "viewer"})
    {:ok, _view, html} = conn |> log_in_user(t, viewer) |> live("/usage/setup")
    assert html =~ "A-SH-…"
    refute html =~ ios.key
    assert html =~ "metriowl-swift"
    assert html =~ "aptabase-swift"
    assert html =~ "Einstellungen → In-App-Support"
  end

  test "the guide is linked from the dashboard and the settings", %{conn: conn, tenant: t} do
    conn = log_in_user(conn, t, TestTenants.admin(t))
    {:ok, _view, html} = live(conn, "/usage")
    assert html =~ ~s(href="/usage/setup")
    {:ok, _view, html} = live(conn, "/settings/usage")
    assert html =~ ~s(href="/usage/setup")
  end
end
