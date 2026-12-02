defmodule MetriOwlWeb.Sales.EarningsLiveTest do
  @moduledoc """
  The earnings views in the browser: chart blocks on `/sales` (add, configure, legend, currency, day detail, pin to
  the overview), the personal overview `/` with earnings, goal, top apps, templates and the money mode, and the goal
  settings page. Money stays hidden from viewers without financial access.
  """
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.SalesIntelFixtures

  alias MetriOwl.Sales.{DashboardLayout, Dashboards, Goals, HomeViews}
  alias MetriOwl.SalesFixtures

  setup %{conn: conn} do
    tenant = TestTenants.a()
    today = MetriOwl.Sales.Filters.pacific_today()
    alpha = app_fixture(tenant, %{name: "Alpha App", apple_id: "7101"})
    beta = app_fixture(tenant, %{name: "Beta App", apple_id: "7102"})
    source = source!(tenant)
    from = Date.add(today, -20)
    to = Date.add(today, -1)
    sales_series(tenant, source, alpha, from, to, 3, price: "2.00")
    sales_series(tenant, source, beta, from, to, 1, price: "5.00", currency: "USD")
    sales_series(tenant, source, beta, from, to, 1, price: "1.00", kind: "subscription")
    download_series(tenant, source, alpha, from, to, 4, %{platform: "ios"})
    MetriOwl.Fixtures.review_fixture(tenant, alpha, %{rating: 1})

    viewer = SalesFixtures.user_with_role(tenant, "viewer")
    %{conn: conn, tenant: tenant, admin: TestTenants.admin(tenant), viewer: viewer, alpha: alpha}
  end

  defp open(conn, tenant, user, path) do
    conn = log_in_user(conn, tenant, user)
    _ = live(conn, path)
    {:ok, view, _html} = live(conn, path)
    {view, render_async(view, 5_000)}
  end

  describe "chart blocks on /sales" do
    test "add a chart, change it, hide a series, switch the currency, open a day, pin it", %{
      conn: conn,
      tenant: tenant,
      admin: admin
    } do
      {view, _html} = open(conn, tenant, admin, "/sales")
      view |> element("#sales-customize") |> render_click()
      view |> element("#sales-customize-panel-add-chart") |> render_click()

      [dashboard] = Dashboards.list(actor(tenant, admin))
      [chart] = dashboard |> Dashboards.layout() |> Enum.filter(&DashboardLayout.chart?(&1.id))
      chart_dom_id = "sales-block-#{chart.id}"
      assert_push_event(view, "board_scroll_to", %{id: ^chart_dom_id})
      html = render_async(view, 5_000)
      assert html =~ "Einnahmen · Nach App"
      assert html =~ "Alpha App"

      view
      |> form("#sales-block-settings-#{chart.id}", %{"block" => chart.id, "metric" => "units_sold", "split" => "none"})
      |> render_change()

      assert render_async(view, 5_000) =~ "Verkaufte Einheiten"

      view
      |> form("#sales-block-settings-#{chart.id}", %{"block" => chart.id, "metric" => "earnings", "split" => "app"})
      |> render_change()

      render_async(view, 5_000)
      view |> element("#sales-customize") |> render_click()
      render_async(view, 5_000)

      view |> element(~s(#sales-chart-#{chart.id} button.sxLegendBtn), "Alpha App") |> render_click()
      assert render_async(view, 5_000) =~ ~s(sxLegendBtn off)

      view |> element(~s(#sales-chart-#{chart.id} button.sxSegmentBtn), "USD") |> render_click()
      assert render_async(view, 5_000) =~ "$"

      render_hook(view, "chart_day", %{"block" => chart.id, "index" => 0})
      assert has_element?(view, "#chart-detail-#{chart.id}")
      view |> element("#chart-detail-#{chart.id} button", "Schließen") |> render_click()
      refute has_element?(view, "#chart-detail-#{chart.id}")

      view |> element("#sales-customize") |> render_click()
      view |> element(~s([data-pin-block="#{chart.id}"])) |> render_click()
      home = HomeViews.ensure(actor(tenant, admin), "de")
      assert Enum.any?(HomeViews.layout(home), &(DashboardLayout.chart?(&1.id) and &1.settings["metric"] == "earnings"))

      view |> element(~s([data-remove-block="#{chart.id}"])) |> render_click()
      [dashboard] = Dashboards.list(actor(tenant, admin))
      refute Enum.any?(Dashboards.layout(dashboard), &DashboardLayout.chart?(&1.id))
    end

    test "converted amounts follow the filter and save the personal target currency", %{
      conn: conn,
      tenant: tenant,
      admin: admin
    } do
      {view, _html} = open(conn, tenant, admin, "/sales?amounts=converted")
      assert has_element?(view, ~s(select[name=amounts] option[value=converted][selected]))

      view
      |> form("#sales-filters", %{"amounts" => "converted", "target" => "USD"})
      |> render_change(%{"_target" => ["target"]})

      assert MetriOwl.Sales.Preferences.personal_currency(actor(tenant, admin)) == "USD"
    end

    test "viewers without financial access get no money measures", %{conn: conn, tenant: tenant, viewer: viewer} do
      {view, _html} = open(conn, tenant, viewer, "/sales")
      refute has_element?(view, "select[name=amounts]")
      view |> element("#sales-customize") |> render_click()
      view |> element("#sales-customize-panel-add-chart") |> render_click()
      html = render_async(view, 5_000)
      refute html =~ "Einnahmen ·"
      assert html =~ "Downloads"
    end
  end

  describe "the personal overview" do
    test "admins see earnings, goal and top apps; templates and the money mode", %{
      conn: conn,
      tenant: tenant,
      admin: admin
    } do
      {:ok, _} = Goals.set(actor(tenant, admin), nil, Date.utc_today() |> Date.to_iso8601() |> binary_part(0, 7), "500")
      {view, html} = open(conn, tenant, admin, "/")

      assert html =~ "Einnahmen"
      # Which of the two the day tile says depends on the calendar (see `HomeBlocksTest`).
      assert html =~ ~r/(Gestern|Letzter Berichtstag) \(/
      assert html =~ "Monatsziel"
      assert html =~ "Top-Apps nach Einnahmen"
      assert html =~ "Alpha App"

      view |> form("#home-amounts", %{"amounts" => "payouts"}) |> render_change()
      assert HomeViews.amounts(HomeViews.ensure(actor(tenant, admin), "de")) == "payouts"

      view |> form("#home-use", %{"from" => "preset:support"}) |> render_submit()
      refute has_element?(view, "#home-block-earnings")

      view |> form("#home-publish", %{"name" => "Team-Start"}) |> render_submit()
      [template] = HomeViews.templates(actor(tenant, admin))
      view |> element(~s(button[phx-click=home_default][phx-value-id="#{template.id}"])) |> render_click()
      assert [%{default_template: true}] = HomeViews.templates(actor(tenant, admin))
    end

    test "customise: hide, show and add a chart on the overview", %{conn: conn, tenant: tenant, admin: admin} do
      {view, _html} = open(conn, tenant, admin, "/")
      view |> element("#home-customize") |> render_click()
      view |> element(~s([data-hide-block="top_apps"])) |> render_click()
      refute has_element?(view, "#home-block-top_apps")
      view |> element(~s(#home-customize-panel [data-show-block="top_apps"])) |> render_click()
      assert has_element?(view, "#home-block-top_apps")

      view |> element("#home-customize-panel-add-chart") |> render_click()
      assert_push_event(view, "board_scroll_to", %{id: "home-block-chart-" <> _})
      assert render_async(view, 5_000) =~ "home-chart-chart-"
    end

    test "viewers see no money blocks", %{conn: conn, tenant: tenant, viewer: viewer} do
      {view, html} = open(conn, tenant, viewer, "/")
      refute html =~ "Top-Apps nach Einnahmen"
      refute has_element?(view, "#home-amounts")
      refute has_element?(view, "#home-block-earnings")
    end
  end

  describe "goal settings" do
    test "admins set the team currency and goals; others are sent away", %{
      conn: conn,
      tenant: tenant,
      admin: admin,
      viewer: viewer,
      alpha: alpha
    } do
      {view, _html} = open(conn, tenant, admin, "/settings/sales/goals")
      view |> form("#target-currency", %{"currency" => "USD"}) |> render_submit()
      assert MetriOwl.Sales.Preferences.team_currency(actor(tenant, admin)) == "USD"

      view |> form("#goal-team", %{"amount" => "1.234,50"}) |> render_submit()
      assert render(view) =~ "Ziel gespeichert."
      view |> form("#goal-app-#{alpha.id}", %{"amount" => "300"}) |> render_submit()

      month = MetriOwl.Sales.Filters.pacific_today() |> Date.to_iso8601() |> binary_part(0, 7)
      goals = Goals.for_month(actor(tenant, admin), month)
      assert Decimal.equal?(goals.total.amount, Decimal.new("1234.50"))
      assert goals.total.currency == "USD"
      assert Decimal.equal?(goals.apps[alpha.id].amount, Decimal.new("300"))

      conn = log_in_user(build_conn(), tenant, viewer)
      assert {:error, {_redirect, %{to: _}}} = live(conn, "/settings/sales/goals")
    end
  end
end
