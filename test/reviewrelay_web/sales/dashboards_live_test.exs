defmodule ReviewRelayWeb.Sales.DashboardsLiveTest do
  @moduledoc """
  `/sales` as customisable dashboards: filters remembered across sessions (devices), links with filters not saved,
  switching, creating, renaming and deleting dashboards, team templates, and the customise mode (hide, show, width,
  collapse, move, drag and drop order, block settings) with the platforms of the apps.
  """
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.SalesIntelFixtures

  alias ReviewRelay.Sales.{DashboardLayout, Dashboards}
  alias ReviewRelay.SalesFixtures

  setup %{conn: conn} do
    tenant = TestTenants.a()
    today = ReviewRelay.Sales.Filters.pacific_today()
    alpha = app_fixture(tenant, %{name: "Alpha App", apple_id: "7001"})
    _beta = app_fixture(tenant, %{name: "Beta App", apple_id: "7002"})
    source = source!(tenant)
    download_series(tenant, source, alpha, Date.add(today, -10), Date.add(today, -1), 4, %{platform: "ios"})

    insert_daily(tenant, source, alpha, [
      %{report_date: Date.add(today, -2), kind: "download", units: 2, platform: "macos"}
    ])

    %{conn: conn, tenant: tenant, admin: TestTenants.admin(tenant), alpha: alpha}
  end

  defp open(conn, tenant, user, path \\ "/sales") do
    {:ok, view, _html} = conn |> log_in_user(tenant, user) |> live(path)
    {view, render_async(view)}
  end

  defp split_url(url) do
    uri = URI.parse(url)
    {uri.path, URI.decode_query(uri.query || "")}
  end

  describe "remembered filters" do
    test "a filter change is saved and comes back in a new session (another device)", %{
      conn: conn,
      tenant: tenant,
      admin: admin
    } do
      {view, _html} = open(conn, tenant, admin)
      view |> element("a.sxPreset", "90 Tage") |> render_click()
      assert_patch(view)

      view |> form("#sales-filters", %{"kind" => "iap"}) |> render_change(%{"_target" => ["kind"]})
      assert_patch(view)

      [dashboard] = Dashboards.list(actor(tenant, admin))
      assert %{"period" => "90", "kind" => "iap"} = Dashboards.filters(dashboard)

      # a fresh session without params opens with the stored filters
      {view2, _html} = open(build_conn(), tenant, admin)
      assert has_element?(view2, "a.sxPreset.active", "90 Tage")
      assert has_element?(view2, ~s(select[name=kind] option[value=iap][selected]))
    end

    test "a link that arrives with filters shows them without overwriting the dashboard", %{
      conn: conn,
      tenant: tenant,
      admin: admin
    } do
      {_view, _html} = open(conn, tenant, admin, "/sales?country=FR&period=7")
      [dashboard] = Dashboards.list(actor(tenant, admin))
      assert Dashboards.filters(dashboard) == %{}
    end

    test "the activity filter hides apps without activity", %{conn: conn, tenant: tenant, admin: admin} do
      {view, html} = open(conn, tenant, admin)
      assert html =~ "Beta App"

      view |> form("#sales-filters", %{"activity" => "active"}) |> render_change(%{"_target" => ["activity"]})
      assert_patch(view)
      html = render_async(view)
      assert html =~ "Alpha App"
      refute has_element?(view, "#sales-apps", "Beta App")
    end
  end

  describe "dashboards" do
    test "create from a preset, switch, rename and delete", %{conn: conn, tenant: tenant, admin: admin} do
      {view, _html} = open(conn, tenant, admin)
      assert has_element?(view, ".sxBoardTab.active", "Überblick")

      view |> form("#sales-dashboard-create", %{"name" => "", "from" => "preset:revenue"}) |> render_submit()
      {_path, query} = view |> assert_patch() |> split_url()
      render_async(view)
      assert has_element?(view, ".sxBoardTab.active", "Umsatz")
      assert has_element?(view, ~s(#sales-block-apps[data-width="half"]))
      refute has_element?(view, "#sales-block-breakdown")

      view |> form("#sales-dashboard-rename", %{"name" => "Geld"}) |> render_submit()
      assert has_element?(view, ".sxBoardTab.active", "Geld")

      # switching back by tab; the dashboard used last is opened next time
      [first, second] = Dashboards.list(actor(tenant, admin))
      assert second.id == query["d"]
      view |> element(~s(.sxBoardTab[data-dashboard="#{first.id}"])) |> render_click()
      assert has_element?(view, ".sxBoardTab.active", "Überblick")
      {view2, _} = open(build_conn(), tenant, admin)
      assert has_element?(view2, ".sxBoardTab.active", "Überblick")

      view |> element(~s(.sxBoardTab[data-dashboard="#{second.id}"])) |> render_click()
      render_async(view)
      view |> element("#sales-dashboard-menu button", "Dashboard löschen") |> render_click()
      assert_patch(view, "/sales")
      assert [%{id: id}] = Dashboards.list(actor(tenant, admin))
      assert id == first.id
      # the last dashboard has no delete button
      refute has_element?(view, "#sales-dashboard-menu button", "Dashboard löschen")
    end

    test "admins publish team templates that others start from; non-admins cannot publish", %{
      conn: conn,
      tenant: tenant,
      admin: admin
    } do
      {view, _html} = open(conn, tenant, admin)
      view |> element("#sales-dashboard-menu button", "Als Team-Vorlage veröffentlichen") |> render_click()
      assert render(view) =~ "ist jetzt eine Team-Vorlage"

      editor = SalesFixtures.user_with_role(tenant, "editor")
      {view, _html} = open(build_conn(), tenant, editor)
      refute has_element?(view, "#sales-dashboard-menu button", "Als Team-Vorlage veröffentlichen")
      [template] = Dashboards.templates(actor(tenant, editor))
      assert has_element?(view, ~s(#sales-dashboard-create option[value="template:#{template.id}"]))

      view
      |> form("#sales-dashboard-create", %{"name" => "Vom Team", "from" => "template:" <> template.id})
      |> render_submit()

      assert_patch(view)
      assert has_element?(view, ".sxBoardTab.active", "Vom Team")
      # a template cannot be deleted by an editor (no such control, and the event is refused)
      refute has_element?(view, ~s([data-template="#{template.id}"] button))
      render_click(view, "template_delete", %{"id" => template.id})
      assert [_] = Dashboards.templates(actor(tenant, editor))
    end
  end

  describe "customise mode" do
    test "hide, show, width, collapse, move and settings are saved right away", %{
      conn: conn,
      tenant: tenant,
      admin: admin
    } do
      {view, _html} = open(conn, tenant, admin)
      refute has_element?(view, "#sales-customize-panel")
      view |> element("#sales-customize") |> render_click()
      assert has_element?(view, "#sales-customize-panel")

      stored = fn -> actor(tenant, admin) |> Dashboards.list() |> hd() |> Dashboards.layout() end

      view |> element(~s(button[data-hide-block="breakdown"])) |> render_click()
      refute has_element?(view, "#sales-block-breakdown")
      assert DashboardLayout.get(stored.(), "breakdown").hidden

      view |> element(~s(button[data-show-block="breakdown"])) |> render_click()
      assert has_element?(view, "#sales-block-breakdown")

      view |> element(~s(#sales-block-series button[phx-value-width="half"])) |> render_click()
      assert has_element?(view, ~s(#sales-block-series[data-width="half"]))

      # without Google Play the store comparison is not shown and never takes part in a move
      shown = fn -> stored.() |> Enum.map(& &1.id) |> List.delete("stores") end
      refute has_element?(view, "#sales-block-stores")
      view |> element(~s(#sales-block-series button[phx-value-dir="up"])) |> render_click()
      assert shown.() |> Enum.take(2) == ["series", "kpis"]

      render_hook(view, "block_order", %{"ids" => ["apps", "series", "kpis"]})
      assert shown.() |> Enum.take(3) == ["apps", "series", "kpis"]

      view
      |> form("#sales-block-settings-apps", %{"view" => "table", "sort" => "name", "top" => "0"})
      |> render_change()

      render_async(view)
      assert has_element?(view, ~s(#sales-apps [data-apps-view="table"]))
      assert %{"view" => "table", "sort" => "name"} = DashboardLayout.get(stored.(), "apps").settings

      view |> element("#sales-customize") |> render_click()
      refute has_element?(view, "#sales-customize-panel")

      view |> element(~s(#sales-block-products button.sxBlockToggle)) |> render_click()
      assert has_element?(view, ~s(#sales-block-products[data-collapsed="true"]))
      refute has_element?(view, "#sales-products")
      assert DashboardLayout.get(stored.(), "products").collapsed

      view |> element(~s(#sales-block-products button.sxBlockToggle)) |> render_click()
      render_async(view)
      assert has_element?(view, "#sales-products")
    end

    test "admins are told about duplicate apps and where to merge them; others are not", %{
      conn: conn,
      tenant: tenant,
      admin: admin
    } do
      {view, _html} = open(conn, tenant, admin)
      refute has_element?(view, "#sales-duplicate-apps")

      app_fixture(tenant, %{name: "Alpha App", apple_id: "7001"})
      {view, _html} = open(build_conn(), tenant, admin)
      assert has_element?(view, "#sales-duplicate-apps", "1 App ist doppelt vorhanden")
      assert has_element?(view, "#sales-duplicate-apps", "Alpha App")
      assert has_element?(view, ~s(#sales-duplicate-apps a[href="/stores#store-duplicates"]))

      viewer = SalesFixtures.user_with_role(tenant, "viewer")
      {view, _html} = open(build_conn(), tenant, viewer)
      refute has_element?(view, "#sales-duplicate-apps")
    end

    test "apps name their platforms", %{conn: conn, tenant: tenant, admin: admin, alpha: alpha} do
      {view, _html} = open(conn, tenant, admin)
      assert has_element?(view, ~s([data-app-card="#{alpha.id}"] .sxPlatformBadge[data-platform="ios"]), "iOS")
      assert has_element?(view, ~s([data-app-card="#{alpha.id}"] .sxPlatformBadge[data-platform="macos"]), "macOS")
    end

    test "events for unknown blocks change nothing and never crash", %{conn: conn, tenant: tenant, admin: admin} do
      {view, _html} = open(conn, tenant, admin)
      render_click(view, "block_width", %{"id" => "nope", "width" => "half"})
      render_click(view, "block_move", %{"id" => "nope", "dir" => "up"})
      render_hook(view, "block_order", %{"ids" => ["<script>"]})
      render_change(view, "block_setting", %{"block" => "apps", "view" => "evil"})
      layout = actor(tenant, admin) |> Dashboards.list() |> hd() |> Dashboards.layout()
      assert Enum.map(layout, & &1.id) == DashboardLayout.blocks()
      assert DashboardLayout.get(layout, "apps").settings == %{}
    end
  end
end
