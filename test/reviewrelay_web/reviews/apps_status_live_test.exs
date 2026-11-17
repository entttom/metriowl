defmodule ReviewRelayWeb.AppsStatusLiveTest do
  @moduledoc "/apps: the status of an app covers every store it is linked in, with the words of its “Stores” section."
  use ReviewRelayWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import ReviewRelay.ReviewsFixtures

  setup %{conn: conn} do
    tenant = TestTenants.a()
    {:ok, conn: log_in_user(conn, tenant, TestTenants.admin(tenant)), tenant: tenant}
  end

  test "an app in both stores shows a failing Google Play fetch", %{conn: conn, tenant: tenant} do
    gp = google_connection_fixture(tenant)

    app =
      apple_app_fixture(tenant, %{
        name: "Both Stores",
        last_polled_at: DateTime.utc_now(),
        google_play_connection_id: gp.id,
        google_package_name: "com.example.bothstores",
        google_play_enabled: true,
        google_last_error: "Google Play 403: denied"
      })

    {:ok, view, _html} = live(conn, ~p"/apps")
    assert has_element?(view, "#app-#{app.id} .badge.bad", "Abruf fehlgeschlagen")

    {:ok, view, _html} = live(conn, ~p"/apps/#{app.id}")
    assert render(view) =~ "Abruf fehlgeschlagen"
    refute render(view) =~ "Synchronisierung fehlgeschlagen"
  end

  test "an Android-only app of a disabled Google Play account is paused", %{conn: conn, tenant: tenant} do
    gp = google_connection_fixture(tenant, %{enabled: false})

    app =
      app_fixture(tenant, %{
        name: "Paused Android",
        bundle_id: nil,
        google_play_connection_id: gp.id,
        google_package_name: "com.example.pausedandroid",
        google_play_enabled: true,
        google_last_polled_at: DateTime.utc_now()
      })

    {:ok, view, _html} = live(conn, ~p"/apps")
    assert has_element?(view, "#app-#{app.id} .badge", "Pausiert")
  end
end
