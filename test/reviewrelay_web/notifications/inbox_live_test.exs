defmodule ReviewRelayWeb.NotificationsLive.IndexTest do
  # Port of src/app/notifications/page.tsx and /api/notifications/{read,retry-email,retry-delivery}.
  use ReviewRelayWeb.ConnCase, async: true

  import ReviewRelay.Fixtures.Notifications
  alias ReviewRelay.Notifications.{Data, Inbox}

  setup %{conn: conn} do
    tenant = TestTenants.a()
    user = user_fixture(tenant, %{telegram_user_id: "4711"})
    %{conn: log_in_user(conn, tenant, user), tenant: tenant, user: user}
  end

  test "renders own notifications with delivery state and the unread filter", %{conn: conn, tenant: tenant, user: user} do
    notification_fixture(tenant, user, %{title: "Unread one", email_status: "error", email_error: "SMTP kaputt"})
    notification_fixture(tenant, user, %{title: "Read one", read_at: DateTime.utc_now()})
    other = user_fixture(tenant)
    notification_fixture(tenant, other, %{title: "Not mine"})

    {:ok, view, html} = live(conn, "/notifications")
    assert html =~ "Unread one"
    assert html =~ "Read one"
    refute html =~ "Not mine"
    assert html =~ "Zustellproblem"
    assert html =~ "SMTP kaputt"

    html = view |> element("a.tab", "Ungelesen") |> render_click()
    assert html =~ "Unread one"
    refute html =~ "Read one"
  end

  test "a held-back delivery reads “not sent”, a disabled channel “not enabled”", %{
    conn: conn,
    tenant: tenant,
    user: user
  } do
    notification_fixture(tenant, user, %{
      title: "Held",
      push_status: "skipped",
      push_error: ReviewRelay.Notifications.Throttle.note("push")
    })

    {:ok, _view, html} = live(conn, "/notifications")
    assert html =~ "Push · nicht gesendet"
    assert html =~ "E-Mail · nicht aktiviert"
    assert html =~ "Push-Limit erreicht"
  end

  test "mark read: one row, then all rows; another user's id is not found", %{conn: conn, tenant: tenant, user: user} do
    row = notification_fixture(tenant, user, %{title: "A"})
    notification_fixture(tenant, user, %{title: "B"})
    foreign = notification_fixture(tenant, user_fixture(tenant), %{title: "C"})
    actor = actor(tenant, user)

    {:ok, view, _html} = live(conn, "/notifications")
    assert render_click(view, "mark_read", %{"id" => foreign.id}) =~ "Die Benachrichtigung wurde nicht gefunden."
    assert is_nil(Data.reload(tenant.id, foreign).read_at)

    assert render_click(view, "mark_read", %{"id" => row.id}) =~ "Benachrichtigung wurde als gelesen markiert."
    assert Inbox.unread_count(actor) == 1
    assert render_click(view, "mark_read", %{}) =~ "Alle Benachrichtigungen wurden als gelesen markiert."
    assert Inbox.unread_count(actor) == 0
  end

  test "retry only from error and only for enabled channels", %{conn: conn, tenant: tenant, user: user} do
    email = notification_fixture(tenant, user, %{email_status: "error", email_error: "x"})
    sent = notification_fixture(tenant, user, %{email_status: "sent"})
    telegram = notification_fixture(tenant, user, %{telegram_status: "error", telegram_error: "y"})
    preferences_fixture(tenant, user, %{telegram_enabled: true})

    {:ok, view, _html} = live(conn, "/notifications")

    assert render_click(view, "retry", %{"id" => email.id, "channel" => "email"}) =~
             "erneut in die Versandwarteschlange"

    assert %{email_status: "pending", email_error: nil} = Data.reload(tenant.id, email)

    assert render_click(view, "retry", %{"id" => sent.id, "channel" => "email"}) =~
             "keinen fehlgeschlagenen E-Mail-Versand"

    assert render_click(view, "retry", %{"id" => telegram.id, "channel" => "push"}) =~
             "Dieser Kanal ist für dieses Ereignis derzeit deaktiviert."

    assert render_click(view, "retry", %{"id" => telegram.id, "channel" => "telegram"}) =~
             "Telegram-Benachrichtigung wurde erneut"

    assert Data.reload(tenant.id, telegram).telegram_status == "pending"
    assert render_click(view, "retry", %{"id" => email.id, "channel" => "sms"}) =~ "Ungültiger Benachrichtigungskanal."
  end

  test "web channel off shows the callout; empty inbox shows the empty state", %{conn: conn, tenant: tenant, user: user} do
    preferences_fixture(tenant, user, %{web_enabled: false})
    {:ok, _view, html} = live(conn, "/notifications")
    assert html =~ "Web-Benachrichtigungen sind deaktiviert."
    assert html =~ "Noch keine Benachrichtigungen"
  end

  test "signed-out visitors are sent to the login", %{tenant: _tenant} do
    assert {:error, {:redirect, %{to: "/login"}}} =
             live(Phoenix.ConnTest.build_conn() |> init_test_session(%{}), "/notifications")
  end

  test "a user of tenant B never sees tenant A's notifications", %{tenant: tenant, user: user} do
    notification_fixture(tenant, user, %{title: "Tenant A secret"})
    other = TestTenants.b()
    conn = log_in_user(Phoenix.ConnTest.build_conn(), other, TestTenants.admin(other))
    {:ok, _view, html} = live(conn, "/notifications")
    refute html =~ "Tenant A secret"
  end
end
