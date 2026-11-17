defmodule ReviewRelayWeb.DashboardPollLiveTest do
  @moduledoc "Dashboard “Fetch reviews”: a failing app points to the store accounts (the old settings pages are gone)."
  use ReviewRelayWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import ReviewRelay.ReviewsFixtures

  test "a failing Google Play app is reported with a pointer to the store accounts", %{conn: conn} do
    tenant = TestTenants.a()
    conn = log_in_user(conn, tenant, TestTenants.admin(tenant))
    asc_connection_fixture(tenant)
    gp = google_connection_fixture(tenant)
    app = app_fixture(tenant)
    review_fixture(tenant, app)

    app_fixture(tenant, %{
      bundle_id: nil,
      google_play_connection_id: gp.id,
      google_package_name: "com.example.failing",
      google_play_enabled: true
    })

    Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
      case conn.host do
        "oauth2.googleapis.com" -> Req.Test.json(conn, %{access_token: "tok", expires_in: 3600})
        _ -> conn |> Plug.Conn.put_status(403) |> Req.Test.json(%{error: %{code: 403, message: "denied"}})
      end
    end)

    # The first visit may be the one-time onboarding redirect.
    _ = live(conn, ~p"/")
    {:ok, view, _html} = live(conn, ~p"/")
    view |> element("button[phx-click='poll_now']") |> render_click()
    html = render_async(view, 5_000)

    assert html =~ "Nicht alle Apps konnten abgefragt werden: Google Play (1)."
    assert html =~ "Details stehen unter Store-Konten beim jeweiligen Konto und auf der Seite der App."
    refute html =~ "Einstellungen › Apps bzw. Google Play"
  end
end
