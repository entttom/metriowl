defmodule ReviewRelayWeb.Insights.AnalyticsLiveTest do
  @moduledoc "Auswertung (/analytics) and the /insights redirect."
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.InsightsFixtures

  setup %{conn: conn} do
    tenant = TestTenants.a()
    app!(tenant, "lv-a", "Alpha Visible")
    app!(tenant, "lv-b", "Beta Hidden")

    for {id, app, rating, days} <- [
          {"lv-1", "lv-a", 1, 2},
          {"lv-2", "lv-a", 5, 3},
          {"lv-3", "lv-b", 2, 1},
          {"lv-4", "lv-a", 4, 40}
        ] do
      review!(tenant, app, id, rating: rating, body: "Text #{id}", app_version: "1.0", territory: "DE", at: ago(days))
    end

    %{tenant: tenant, conn: conn, admin: TestTenants.admin(tenant)}
  end

  test "overview shows KPIs, distribution, apps compared and the period switch", %{
    conn: conn,
    tenant: tenant,
    admin: admin
  } do
    {:ok, view, html} = conn |> log_in_user(tenant, admin) |> live("/analytics")

    assert html =~ "ixKpiRow"
    # default locale is German (msgid English, msgstr German in insights.po)
    assert html =~ "Auswertung"
    assert html =~ "Braucht Aufmerksamkeit"
    assert has_element?(view, "#apps-compared")
    assert has_element?(view, ".ixDist .ixDistRow", "★")
    assert has_element?(view, "nav.segmented a[aria-current=page]", "30")
    assert html =~ "Alpha Visible"
    assert html =~ "Beta Hidden"
    assert has_element?(view, "#ix-legacy-hash[phx-hook=InsightsLegacyHashRedirect]")

    html = view |> element("nav.segmented a", "7") |> render_click()
    assert html =~ ~s(aria-current="page")
    assert_patched(view, "/analytics?period=7")
  end

  test "a restricted viewer only sees accessible apps and no team tab", %{conn: conn, tenant: tenant} do
    {user, _actor} = restricted_actor(tenant, ["lv-a"])
    {:ok, view, html} = conn |> log_in_user(tenant, user) |> live("/analytics?tab=team")

    refute html =~ "Beta Hidden"
    refute has_element?(view, "#apps-compared")
    refute has_element?(view, "#team-process")
    refute has_element?(view, ~s(a.tab[href="/analytics?tab=team"]))
    assert has_element?(view, ".ixKpiRow")
  end

  test "reports tab lists fixed known issues and reports; admins can refresh (insights_run)", %{
    conn: conn,
    tenant: tenant,
    admin: admin
  } do
    now = NaiveDateTime.utc_now()

    sql!(
      tenant,
      "INSERT INTO known_issues (id,app_id,title,status,severity,fixed_version,verification_status,recurrence_count,created_at,updated_at) VALUES ('lv-ki','lv-a','Login crash','fixed','critical','1.1','regression',2,$1,$1)",
      [now]
    )

    {:ok, view, html} = conn |> log_in_user(tenant, admin) |> live("/analytics?tab=reports")
    assert has_element?(view, "#fix-verification")
    assert html =~ "Login crash"
    assert has_element?(view, ".ixCallout.bad")

    view |> element("button[phx-click=insights_run]") |> render_click()
    assert_patched(view, "/analytics?tab=reports")
    assert render(view) =~ "flash"
    assert value!(tenant, "SELECT COUNT(*) FROM insight_reports WHERE type='management_summary'") == 2
  end

  test "team tab (admins) shows the team process and AI cost", %{conn: conn, tenant: tenant, admin: admin} do
    {:ok, view, _html} = conn |> log_in_user(tenant, admin) |> live("/analytics?tab=team")
    assert has_element?(view, "#team-process")
    assert has_element?(view, "#ai-cost")
  end

  test "viewers cannot trigger insights_run", %{conn: conn, tenant: tenant} do
    {user, _actor} = restricted_actor(tenant, ["lv-a"])
    {:ok, view, _html} = conn |> log_in_user(tenant, user) |> live("/analytics?tab=reports")
    refute has_element?(view, "button[phx-click=insights_run]")
    render_hook(view, "insights_run", %{})
    assert value!(tenant, "SELECT COUNT(*) FROM insight_reports") == 0
  end

  test "/insights redirects permanently to the reports tab and keeps other parameters", %{conn: conn} do
    # The session plug of the browser pipeline expects a session store in tests (no session cookie yet).
    fresh = fn -> init_test_session(build_conn(), %{}) end
    conn1 = get(init_test_session(conn, %{}), "/insights?app=lv-a&tab=bogus")
    assert conn1.status == 308
    assert redirected_to(conn1, 308) == "/analytics?app=lv-a&tab=reports"

    assert redirected_to(get(fresh.(), "/insights?tab=team"), 308) == "/analytics?tab=team"
    assert redirected_to(get(fresh.(), "/insights"), 308) == "/analytics?tab=reports"
  end

  test "signed-out users are sent to the login", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/login"}}} = conn |> init_test_session(%{}) |> live("/analytics")
  end
end
