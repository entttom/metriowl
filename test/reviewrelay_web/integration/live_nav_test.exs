defmodule ReviewRelayWeb.Integration.LiveNavTest do
  @moduledoc "Notifications wish 1: the unread badge of the navigation updates without a page change."
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.Fixtures.Notifications
  alias ReviewRelay.Notifications.Inbox

  setup %{conn: conn} do
    tenant = TestTenants.a()
    user = user_fixture(tenant)
    %{conn: log_in_user(conn, tenant, user), tenant: tenant, user: user}
  end

  test "a new notification updates the badge of an open page; the inbox still reloads its list",
       %{conn: conn, tenant: tenant, user: user} do
    {:ok, view, html} = live(conn, "/reviews")
    assert html =~ "keine ungelesen"

    notification_fixture(tenant, user, %{title: "Fresh"})
    Inbox.broadcast_changed(tenant.id, user.id)
    assert render(view) =~ "1 ungelesen"

    {:ok, inbox, html} = live(conn, "/notifications")
    refute html =~ "Second"
    notification_fixture(tenant, user, %{title: "Second"})
    Inbox.broadcast_changed(tenant.id, user.id)
    html = render(inbox)
    assert html =~ "Second"
    assert html =~ "2 ungelesen"
  end
end
