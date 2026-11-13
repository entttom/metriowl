defmodule ReviewRelayWeb.Parity.SalesAccessChecksTest do
  @moduledoc """
  Access checks of every route of the sales and ASO areas: anonymous visitors are sent to the login, other tenants'
  users never reach this tenant's apps, non-admins never reach the settings pages and the CSV export demands a session.
  """
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.InsightsFixtures, only: [restricted_actor: 2]
  import ReviewRelay.SalesFixtures

  @tenant_pages ~w(/sales /sales/insights /sales/reports /sales/payouts /aso)
  @admin_pages ~w(/stores /settings/sales/access /settings/sales/alerts)

  setup %{conn: conn} do
    a = TestTenants.a()
    b = TestTenants.b()
    app_a = app_fixture(a, %{name: "Only in A"})
    %{conn: conn, a: a, b: b, app_a: app_a}
  end

  test "anonymous visitors are redirected to the login on every page", %{conn: conn, app_a: app} do
    for path <- @tenant_pages ++ @admin_pages ++ ["/sales/apps/#{app.id}", "/aso/apps/#{app.id}", "/sales/reports/x"] do
      assert conn |> get(path) |> redirected_to() =~ "/login", path
    end

    # The former sales data settings only forward to the store overview, which is itself behind the login.
    assert conn |> get("/settings/sales") |> redirected_to(308) == "/stores"
  end

  test "the CSV export needs a session", %{conn: conn} do
    assert conn |> get("/api/sales/export?kind=daily") |> response(401)
    assert build_conn() |> get("/api/sales/export?kind=payouts") |> response(401)
  end

  test "signed-in users reach the tenant pages", %{conn: conn, a: a} do
    viewer = user_with_role(a, "viewer")

    for path <- @tenant_pages do
      assert conn |> log_in_user(a, viewer) |> get(path) |> html_response(200), path
    end
  end

  test "users of another tenant get nothing of this tenant's apps", %{conn: conn, a: a, b: b, app_a: app} do
    admin_b = TestTenants.admin(b)

    for path <- ["/sales/apps/#{app.id}", "/aso/apps/#{app.id}"] do
      assert_error_sent 404, fn -> conn |> log_in_user(b, admin_b) |> get(path) end
    end

    # B's pages list none of A's data
    html = build_conn() |> log_in_user(b, admin_b) |> get("/aso") |> html_response(200)
    refute html =~ "Only in A"
    refute html =~ app.id

    # a session of tenant A is not valid for B's data either: B's user cannot export A's apps
    build_conn() |> log_in_user(b, admin_b) |> get("/api/sales/export?kind=daily&apps=#{app.id}")
    assert rows(a, "sales.exported") == 0
    assert rows(b, "sales.exported") == 1
  end

  test "restricted users get a 404 for apps outside their access", %{a: a, app_a: app} do
    other = app_fixture(a, %{name: "Other"})
    {user, _} = restricted_actor(a, [other.id])

    for path <- ["/sales/apps/#{app.id}", "/aso/apps/#{app.id}"] do
      assert_error_sent 404, fn -> build_conn() |> log_in_user(a, user) |> get(path) end
    end

    assert build_conn() |> log_in_user(a, user) |> get("/sales/apps/#{other.id}") |> html_response(200) =~ "Other"
  end

  test "non-admins are kept out of the settings pages", %{a: a} do
    for role <- ["viewer", "editor"], path <- @admin_pages do
      user = user_with_role(a, role)
      conn = build_conn() |> log_in_user(a, user) |> get(path)
      assert conn.status in [301, 302, 403, 404], "#{role} #{path}: #{conn.status}"
      refute conn.status == 200
    end

    admin = TestTenants.admin(a)

    for path <- @admin_pages do
      assert build_conn() |> log_in_user(a, admin) |> get(path) |> html_response(200), path
    end

    # The old address forwards everybody to /stores, where the check above applies.
    for role <- ["viewer", "editor"] do
      conn = build_conn() |> log_in_user(a, user_with_role(a, role)) |> get("/settings/sales")
      assert redirected_to(conn, 308) == "/stores"
    end
  end

  test "the payout page and export of payouts are closed for people without financial access", %{a: a} do
    editor = user_with_role(a, "editor")
    html = build_conn() |> log_in_user(a, editor) |> get("/sales/payouts") |> html_response(200)
    assert html =~ "Nur für berechtigte Personen"
    assert build_conn() |> log_in_user(a, editor) |> get("/api/sales/export?kind=payouts") |> response(403)
  end

  defp rows(tenant, event) do
    require Ash.Query

    ReviewRelay.Accounts.AuditLog
    |> Ash.Query.filter(event == ^event)
    |> Ash.read!(ReviewRelay.Tenancy.system_opts(tenant.id))
    |> length()
  end
end
