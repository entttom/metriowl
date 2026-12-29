defmodule MetriOwlWeb.Sales.OverviewLiveTest do
  @moduledoc """
  `/sales`: empty states, German rendering, URL filter state (round trips, presets, drop of the granularity),
  app restriction and the money-free view of non-financial actors. Figures are covered by the component tests
  (`sales_components_test.exs`, `sections_test.exs`); the domain stubs return empty results here.
  """
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.InsightsFixtures, only: [restricted_actor: 2]
  import MetriOwl.SalesFixtures

  alias MetriOwl.Sales.Filters
  alias MetriOwlWeb.SalesLive.State

  setup %{conn: conn} do
    tenant = TestTenants.a()
    alpha = app_fixture(tenant, %{name: "Alpha App"})
    beta = app_fixture(tenant, %{name: "Beta App"})
    gamma = app_fixture(tenant, %{name: "Gamma Hidden"})

    %{
      tenant: tenant,
      conn: conn,
      admin: TestTenants.admin(tenant),
      alpha: alpha,
      beta: beta,
      gamma: gamma
    }
  end

  defp open(conn, tenant, user, path \\ "/sales") do
    {:ok, view, _html} = conn |> log_in_user(tenant, user) |> live(path)
    {view, render_async(view)}
  end

  describe "empty and German" do
    test "an admin without a source gets the next step", %{conn: conn, tenant: tenant, admin: admin} do
      {view, html} = open(conn, tenant, admin)

      assert html =~ "Verkäufe &amp; Umsatz"
      assert html =~ "Noch keine Verkaufsdaten"
      assert html =~ "der API-Schlüssel braucht die Rolle Vertrieb, Finanzen oder Admin"
      assert has_element?(view, ~s(a[href="/stores"]), "Verkaufsdaten verbinden")
      # the header link is named like the page it opens (the former sales data settings are the store accounts)
      assert has_element?(view, ~s(a.button.ghost[href="/stores"]), "Store-Konten")
      refute html =~ "Einstellungen Verkaufsdaten"
      assert has_element?(view, "#sales-filters")
      assert html =~ "CSV-Export"
    end

    test "a viewer is told whom to ask and gets no settings link", %{conn: conn, tenant: tenant} do
      viewer = user_with_role(tenant, "viewer")
      {view, html} = open(conn, tenant, viewer)

      assert html =~ "Bitte einen Workspace-Administrator"
      refute has_element?(view, ~s(main a[href="/stores"]))
    end

    test "English users get English texts", %{conn: conn, tenant: tenant, admin: admin} do
      conn = conn |> put_req_cookie("metriowl_locale", "en") |> log_in_user(tenant, admin)
      {:ok, view, _html} = live(conn, "/sales")
      html = render_async(view)

      assert html =~ "No sales data yet"
      assert html =~ "Connect sales data"
      refute html =~ "Noch keine Verkaufsdaten"
    end
  end

  describe "filters in the URL" do
    test "range, granularity, comparison, country and platform are restored from the URL", %{
      conn: conn,
      tenant: tenant,
      admin: admin
    } do
      to = Date.add(Filters.pacific_today(), -5)
      from = Date.add(to, -20)

      path =
        "/sales?" <>
          URI.encode_query(%{
            "from" => Date.to_iso8601(from),
            "to" => Date.to_iso8601(to),
            "granularity" => "week",
            "compare" => "previous_year",
            "country" => "de",
            "platform" => "macos"
          })

      {view, _html} = open(conn, tenant, admin, path)

      assert has_element?(view, ~s(input[name=from][value="#{from}"]))
      assert has_element?(view, ~s(input[name=to][value="#{to}"]))
      assert has_element?(view, ~s(select[name=granularity] option[value=week][selected]))
      assert has_element?(view, ~s(select[name=compare] option[value=previous_year][selected]))
      assert has_element?(view, ~s(input[name=country][value=DE]))
      assert has_element?(view, ~s(select[name=platform] option[value=macos][selected]))
    end

    test "invalid input is replaced by the defaults, never an error", %{conn: conn, tenant: tenant, admin: admin} do
      {view, html} =
        open(conn, tenant, admin, "/sales?from=nonsense&to=2999-01-01&granularity=hour&compare=x&country=DEU")

      defaults = State.parse(%{}, MetriOwl.Fixtures.actor(tenant, admin))
      assert has_element?(view, ~s(input[name=to][value="#{defaults.to}"]))
      assert has_element?(view, ~s(select[name=granularity] option[value=day][selected]))
      refute html =~ "Fehler"
    end

    test "changing the form pushes a patch with the normalised filters", %{conn: conn, tenant: tenant, admin: admin} do
      {view, _html} = open(conn, tenant, admin)
      today = Filters.pacific_today()
      from = Date.to_iso8601(Date.add(today, -60))
      to = Date.to_iso8601(Date.add(today, -31))

      view
      |> form("#sales-filters", %{
        "from" => from,
        "to" => to,
        "granularity" => "month",
        "compare" => "none",
        "country" => "fr",
        "platform" => "ios"
      })
      |> render_change(%{"_target" => ["granularity"]})

      {path, query} = view |> assert_patch() |> split_url()
      assert path == "/sales"

      assert %{
               "from" => ^from,
               "to" => ^to,
               "granularity" => "month",
               "compare" => "none",
               "country" => "FR",
               "platform" => "ios"
             } = query

      # the URL carries the dashboard and parses back into exactly the filters it was made from
      assert is_binary(query["d"])
      query = Map.delete(query, "d")
      parsed = State.parse(query, MetriOwl.Fixtures.actor(tenant, admin))
      assert State.to_query(parsed) == query
      assert render_async(view) =~ ~s(value="FR")
    end

    test "changing the dates drops an explicit granularity so that the default of the new range applies", %{
      conn: conn,
      tenant: tenant,
      admin: admin
    } do
      {view, _html} = open(conn, tenant, admin, "/sales?granularity=month")
      today = Filters.pacific_today()

      view
      |> form("#sales-filters", %{
        "from" => Date.to_iso8601(Date.add(today, -30)),
        "to" => Date.to_iso8601(Date.add(today, -1))
      })
      |> render_change(%{"_target" => ["from"]})

      {_path, query} = view |> assert_patch() |> split_url()
      assert query["granularity"] == "day"
    end

    test "preset buttons set a relative range ending yesterday and drop the granularity", %{
      conn: conn,
      tenant: tenant,
      admin: admin
    } do
      {view, _html} = open(conn, tenant, admin, "/sales?granularity=week&country=DE")

      view |> element("a.sxPreset", "7 Tage") |> render_click()
      {_path, query} = view |> assert_patch() |> split_url()

      # a relative period instead of fixed dates: a saved dashboard rolls on every day
      assert query["period"] == "7"
      refute Map.has_key?(query, "from")
      refute Map.has_key?(query, "to")
      assert query["country"] == "DE"
      refute Map.has_key?(query, "granularity")
      assert has_element?(view, "a.sxPreset.active", "7 Tage")

      {from, to} = Filters.preset_range(7, Filters.pacific_today())
      assert has_element?(view, ~s(input[name=from][value="#{Date.to_iso8601(from)}"]))
      assert has_element?(view, ~s(input[name=to][value="#{Date.to_iso8601(to)}"]))
    end

    test "the button for the last day shows the last day the stores delivered", %{
      conn: conn,
      tenant: tenant,
      admin: admin
    } do
      last = Date.add(Filters.pacific_today(), -3)
      MetriOwl.SalesIntelFixtures.source!(tenant, %{sales_synced_through: last})
      {view, _html} = open(conn, tenant, admin, "/sales")
      view |> element("a.sxPreset", "Letzter Tag") |> render_click()
      {_path, query} = view |> assert_patch() |> split_url()

      assert query["period"] == "1"
      refute Map.has_key?(query, "from")
      assert has_element?(view, "a.sxPreset.active", "Letzter Tag")

      day = Date.to_iso8601(last)
      assert has_element?(view, ~s(input[name=from][value="#{day}"]))
      assert has_element?(view, ~s(input[name=to][value="#{day}"]))
    end

    test "reset returns to the default filters of the dashboard", %{conn: conn, tenant: tenant, admin: admin} do
      {view, _html} = open(conn, tenant, admin, "/sales?country=DE")
      view |> element("#sales-filters a", "Zurücksetzen") |> render_click()
      {path, query} = view |> assert_patch() |> split_url()
      assert path == "/sales"
      assert Map.delete(query, "d") == %{"period" => "30"}
    end
  end

  describe "apps and access" do
    test "the selector lists exactly the accessible apps; foreign app ids in the URL are ignored", %{
      conn: conn,
      tenant: tenant,
      admin: admin,
      alpha: alpha,
      beta: beta,
      gamma: gamma
    } do
      {admin_view, _} = open(conn, tenant, admin)
      for app <- [alpha, beta, gamma], do: assert(has_element?(admin_view, ~s(input[name="apps[]"][value="#{app.id}"])))

      {user, _actor} = restricted_actor(tenant, [alpha.id, beta.id])
      {view, html} = open(build_conn(), tenant, user, "/sales?apps=#{gamma.id}")

      assert has_element?(view, ~s(input[name="apps[]"][value="#{alpha.id}"]))
      assert has_element?(view, ~s(input[name="apps[]"][value="#{beta.id}"]))
      refute has_element?(view, ~s(input[name="apps[]"][value="#{gamma.id}"]))
      refute html =~ "Gamma Hidden"
      refute html =~ gamma.id
    end

    test "selecting apps keeps them in the URL", %{conn: conn, tenant: tenant, admin: admin, alpha: alpha, beta: beta} do
      {view, _html} = open(conn, tenant, admin)

      view
      |> form("#sales-filters", %{"apps" => [alpha.id, beta.id]})
      |> render_change(%{"_target" => ["apps"]})

      {_path, query} = view |> assert_patch() |> split_url()
      assert query["apps"] |> String.split(",") |> Enum.sort() == Enum.sort([alpha.id, beta.id])
    end

    test "only financial actors see the currency filter and money texts", %{conn: conn, tenant: tenant, admin: admin} do
      editor = user_with_role(tenant, "editor")
      financial_editor = user_with_role(tenant, "editor")
      grant_financial_fixture(tenant, financial_editor)

      {admin_view, _} = open(conn, tenant, admin)
      assert has_element?(admin_view, "input[name=currency]")

      {granted_view, _} = open(build_conn(), tenant, financial_editor)
      assert has_element?(granted_view, "input[name=currency]")

      {view, html} = open(build_conn(), tenant, editor, "/sales?currency=EUR")
      refute has_element?(view, "input[name=currency]")
      refute html =~ "currency"
      refute html =~ "Erlöse"
      refute html =~ "Kundenzahlungen (inkl. Steuern)"
      refute html =~ "Auszahlung"
    end

    test "another tenant's app id in the filter is not selectable", %{conn: conn, tenant: tenant, admin: admin} do
      other = TestTenants.b()
      foreign = app_fixture(other, %{name: "Foreign Secret"})

      {view, html} = open(conn, tenant, admin, "/sales?apps=#{foreign.id}")
      refute html =~ "Foreign Secret"
      refute html =~ foreign.id
      refute has_element?(view, ~s(input[value="#{foreign.id}"]))
    end

    test "the CSV menu offers the exports with the current filters", %{conn: conn, tenant: tenant, admin: admin} do
      {view, _html} = open(conn, tenant, admin, "/sales?country=DE")
      assert has_element?(view, ~s(#sales-export a[data-export-kind=daily][href*="kind=daily"][href*="country=DE"]))
      assert has_element?(view, ~s(#sales-export a[data-export-kind=countries]))
    end
  end

  defp split_url(url) do
    uri = URI.parse(url)
    {uri.path, URI.decode_query(uri.query || "")}
  end
end
