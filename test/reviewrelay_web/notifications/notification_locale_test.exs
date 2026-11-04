defmodule ReviewRelayWeb.Notifications.NotificationLocaleTest do
  @moduledoc "The UI language of a signed-in user becomes the language of their background notifications."
  use ReviewRelayWeb.ConnCase, async: false

  alias ReviewRelay.Notifications.UserLocale

  test "a page load in English stores English, a later German page load clears it", %{conn: conn} do
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    assert UserLocale.get(tenant.id, admin.id) == "de"

    conn = conn |> log_in_user(tenant, admin) |> put_req_cookie("reviewrelay_locale", "en") |> get("/sales")
    assert html_response(conn, 200)
    assert UserLocale.get(tenant.id, admin.id) == "en"
    assert get_session(conn, "notify_locale") == "en"

    conn = conn |> recycle() |> put_req_cookie("reviewrelay_locale", "de") |> get("/sales")
    assert html_response(conn, 200)
    assert UserLocale.get(tenant.id, admin.id) == "de"
  end

  test "anonymous requests store nothing", %{conn: conn} do
    tenant = TestTenants.a()
    conn |> put_req_cookie("reviewrelay_locale", "en") |> get("/login")
    assert UserLocale.english_users(tenant.id) == MapSet.new()
  end
end
