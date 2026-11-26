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
    assert html =~ "https://github.com/aptabase/aptabase-swift"
    assert html =~ ios.key
    assert html =~ MetriOwlWeb.PublicURL.base_url()
    assert html =~ "InstallationID"
    assert html =~ "feature_state"
    refute html =~ android.key

    html = view |> element("a", "Android") |> render_click()
    assert html =~ "com.github.aptabase:aptabase-kotlin:0.1.0"
    assert html =~ "jitpack"
    assert html =~ android.key

    {:ok, _view, html} = live(conn, "/usage/setup?platform=macos")
    assert html =~ "Outgoing Connections"
    assert html =~ "/settings/usage#usage-keys"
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
    assert html =~ "aptabase-swift"
  end

  test "the guide is linked from the dashboard and the settings", %{conn: conn, tenant: t} do
    conn = log_in_user(conn, t, TestTenants.admin(t))
    {:ok, _view, html} = live(conn, "/usage")
    assert html =~ ~s(href="/usage/setup")
    {:ok, _view, html} = live(conn, "/settings/usage")
    assert html =~ ~s(href="/usage/setup")
  end
end
