defmodule ReviewRelayWeb.Sales.AppLiveTest do
  @moduledoc "`/sales/apps/:id`: tabs, filter state per tab, 404 for foreign and restricted apps."
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.InsightsFixtures, only: [restricted_actor: 2]
  import ReviewRelay.SalesFixtures

  setup %{conn: conn} do
    tenant = TestTenants.a()
    app = app_fixture(tenant, %{name: "Pulse Fitness"})
    other_app = app_fixture(tenant, %{name: "Haushaltsbuch"})
    %{conn: conn, tenant: tenant, admin: TestTenants.admin(tenant), app: app, other_app: other_app}
  end

  defp open(conn, tenant, user, path) do
    {:ok, view, _html} = conn |> log_in_user(tenant, user) |> live(path)
    {view, render_async(view)}
  end

  test "renders the app with all six sections and the empty state in German", %{
    conn: conn,
    tenant: tenant,
    admin: admin,
    app: app
  } do
    {view, html} = open(conn, tenant, admin, "/sales/apps/#{app.id}")

    assert html =~ "Pulse Fitness"
    assert html =~ "Noch keine Verkaufsdaten"
    assert has_element?(view, ~s(nav[aria-label="Bereiche dieser App"] a.tab.active), "Überblick")

    for label <- ["Länder & Plattformen", "Funnel", "Abos", "Releases", "Reviews & Umsatz"] do
      assert has_element?(view, "nav.tabs a", label)
    end

    assert has_element?(view, ~s(a[href="/reviews?app=#{app.id}"]))
    assert has_element?(view, ~s(a[href="/aso/apps/#{app.id}"]))
    assert has_element?(view, ~s(.pageBack[href="/sales"]))
    # the app is fixed by the page: no app selector
    refute has_element?(view, ~s(input[name="apps[]"]))
  end

  test "every tab opens without error and keeps the filters", %{conn: conn, tenant: tenant, admin: admin, app: app} do
    {view, _html} = open(conn, tenant, admin, "/sales/apps/#{app.id}?country=DE")

    for {tab, label} <- [
          {"geo", "Länder & Plattformen"},
          {"funnel", "Funnel"},
          {"subscriptions", "Abos"},
          {"releases", "Releases"},
          {"reviews", "Reviews & Umsatz"}
        ] do
      view |> element("nav.tabs a", label) |> render_click()
      {path, query} = split(assert_patch(view))
      assert path == "/sales/apps/#{app.id}"
      assert query["tab"] == tab
      assert query["country"] == "DE"
      refute Map.has_key?(query, "apps")
      assert render_async(view) =~ "Noch keine Verkaufsdaten"
    end
  end

  test "changing a filter keeps the tab and never adds the app list to the URL", %{
    conn: conn,
    tenant: tenant,
    admin: admin,
    app: app
  } do
    {view, _html} = open(conn, tenant, admin, "/sales/apps/#{app.id}?tab=funnel")

    view |> form("#sales-filters", %{"country" => "at"}) |> render_change(%{"_target" => ["country"]})
    {_path, query} = split(assert_patch(view))

    assert query["tab"] == "funnel"
    assert query["country"] == "AT"
    refute Map.has_key?(query, "apps")
  end

  test "unknown tab names fall back to the overview", %{conn: conn, tenant: tenant, admin: admin, app: app} do
    {view, _html} = open(conn, tenant, admin, "/sales/apps/#{app.id}?tab=nope")
    assert has_element?(view, "nav.tabs a.active", "Überblick")
  end

  test "an app of another tenant or outside the user's access is a 404", %{
    conn: conn,
    tenant: tenant,
    admin: admin,
    app: app,
    other_app: other_app
  } do
    foreign = app_fixture(TestTenants.b(), %{name: "Foreign"})

    assert_raise ReviewRelayWeb.ReviewsLive.NotFoundError, fn ->
      conn |> log_in_user(tenant, admin) |> live("/sales/apps/#{foreign.id}")
    end

    assert_raise ReviewRelayWeb.ReviewsLive.NotFoundError, fn ->
      conn |> log_in_user(tenant, admin) |> live("/sales/apps/does-not-exist")
    end

    {user, _actor} = restricted_actor(tenant, [app.id])

    assert_raise ReviewRelayWeb.ReviewsLive.NotFoundError, fn ->
      build_conn() |> log_in_user(tenant, user) |> live("/sales/apps/#{other_app.id}")
    end

    {:ok, _view, html} = build_conn() |> log_in_user(tenant, user) |> live("/sales/apps/#{app.id}")
    assert html =~ "Pulse Fitness"
    refute html =~ "Haushaltsbuch"
  end

  test "money controls are for financial actors only", %{conn: conn, tenant: tenant, admin: admin, app: app} do
    editor = user_with_role(tenant, "editor")

    {admin_view, _} = open(conn, tenant, admin, "/sales/apps/#{app.id}")
    assert has_element?(admin_view, "input[name=currency]")

    {view, html} = open(build_conn(), tenant, editor, "/sales/apps/#{app.id}?currency=EUR")
    refute has_element?(view, "input[name=currency]")
    refute html =~ "currency"
    refute html =~ "Erlöse"
  end

  defp split(url) do
    uri = URI.parse(url)
    {uri.path, URI.decode_query(uri.query || "")}
  end
end
