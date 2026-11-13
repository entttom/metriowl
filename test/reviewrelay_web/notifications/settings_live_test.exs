defmodule ReviewRelayWeb.NotificationsLive.SettingsTest do
  # Port of src/app/notification-settings/page.tsx (+ AccountEmailField, NotificationMatrix, preferences route).
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.Fixtures.NotificationsWeb
  alias ReviewRelay.Notifications.Preferences

  setup %{conn: conn} do
    fake_step_up()
    tenant = TestTenants.a()
    user = user_fixture(tenant)
    %{conn: log_in_user(conn, tenant, user), tenant: tenant, user: user}
  end

  test "renders channels, the 13×4 matrix and the push controls for every role", %{conn: conn} do
    {:ok, _view, html} = live(conn, "/notification-settings")
    assert html =~ "Meine Benachrichtigungen"
    assert html =~ ~s(name="matrix_new_review_web")
    assert html =~ ~s(name="matrix_escalation_telegram")
    assert length(Regex.scan(~r/name="matrix_/, html)) == 52
    assert html =~ "Alle deaktivieren"
    assert html =~ ~s(phx-hook="PushControls")
    assert html =~ "Hinweis: Der E-Mail-Versand (SMTP)"
    assert html =~ "E-Mail-Versand (SMTP) und Browser-Push für den Arbeitsbereich werden von einem Admin verwaltet."
  end

  test "the current-password field only appears when the email changes", %{conn: conn, user: user} do
    {:ok, view, html} = live(conn, "/notification-settings")
    refute html =~ ~s(name="currentPassword")
    html = view |> form("#notification-settings-form") |> render_change(%{"email" => "changed@example.test"})
    assert html =~ ~s(name="currentPassword")
    html = view |> form("#notification-settings-form") |> render_change(%{"email" => String.upcase(user.email)})
    refute html =~ ~s(name="currentPassword")
  end

  test "save validates like the preferences route and stores the matrix", %{conn: conn, tenant: tenant, user: user} do
    {:ok, view, _html} = live(conn, "/notification-settings")

    assert render_submit(view, "save", settings_params(user, %{"timezone" => "Nowhere/City"})) =~
             "Die Zeitzone ist ungültig."

    params = Map.delete(settings_params(user, %{"newReviewMaxRating" => "2"}), "matrix_trend_alert_web")
    assert {:error, {:live_redirect, %{to: "/notification-settings"}}} = render_submit(view, "save", params)

    assert Preferences.for_user(tenant.id, user.id).new_review_max_rating == 2
    refute Preferences.matrix(tenant.id, user.id)["trend_alert:web"]
  end

  test "test push without a browser subscription shows the hint", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/notification-settings")
    assert render_click(view, "test_push", %{}) =~ "noch kein Browser für Web Push registriert"
  end

  test "admins get the link to the workspace delivery settings", %{tenant: tenant} do
    conn = log_in_user(build_conn(), tenant, TestTenants.admin(tenant))
    {:ok, _view, html} = live(conn, "/notification-settings")
    assert html =~ "/settings/delivery"
  end
end
