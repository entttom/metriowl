defmodule ReviewRelayWeb.Aso.AsoLiveTest do
  @moduledoc """
  `/aso` and `/aso/apps/:id`: German rendering with empty data, tabs and URL state, the wiring of editor actions
  (the domain stubs refuse, the page shows the localised answer), viewer restrictions, AI state and 404s.
  Tab contents with data are covered by `aso_components_test.exs`.
  """
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.InsightsFixtures, only: [restricted_actor: 2]
  import ReviewRelay.SalesFixtures

  setup %{conn: conn} do
    tenant = TestTenants.a()
    app = app_fixture(tenant, %{name: "Pulse Fitness", primary_locale: "de-DE", apple_id: "123456"})
    %{conn: conn, tenant: tenant, admin: TestTenants.admin(tenant), app: app}
  end

  defp open(conn, tenant, user, path) do
    {:ok, view, _html} = conn |> log_in_user(tenant, user) |> live(path)
    {view, render_async(view)}
  end

  describe "overview" do
    test "no apps: the next step", %{conn: conn} do
      tenant = TestTenants.b()
      {view, html} = open(conn, tenant, TestTenants.admin(tenant), "/aso")

      assert html =~ "Noch keine Apps"
      assert html =~ "Vorschläge werden nicht automatisch veröffentlicht"
      assert html =~ "Hier gibt es keine Suchvolumen oder Rankings"
      refute has_element?(view, "#aso-apps")
    end

    test "apps without listing data say so instead of showing scores", %{
      conn: conn,
      tenant: tenant,
      admin: admin,
      app: app
    } do
      {view, html} = open(conn, tenant, admin, "/aso")

      assert has_element?(view, ~s(#aso-apps a[href="/aso/apps/#{app.id}"]), "Pulse Fitness")
      assert html =~ "Noch keine Listing-Daten"
      assert html =~ "Offene Vorschläge"
      assert html =~ ~s(<caption class="srOnly">Status der Store-Einträge je App</caption>)
    end

    test "users only see their apps", %{conn: conn, tenant: tenant, app: app} do
      hidden = app_fixture(tenant, %{name: "Streng Geheim"})
      {user, _} = restricted_actor(tenant, [app.id])
      {_view, html} = open(conn, tenant, user, "/aso")

      assert html =~ "Pulse Fitness"
      refute html =~ "Streng Geheim"
      refute html =~ hidden.id
    end
  end

  describe "app page" do
    test "listing tab is the default and explains how to get a listing", %{
      conn: conn,
      tenant: tenant,
      admin: admin,
      app: app
    } do
      {view, html} = open(conn, tenant, admin, "/aso/apps/#{app.id}")

      assert html =~ "Pulse Fitness"
      assert html =~ "Kein Listing für diese Auswahl"
      assert has_element?(view, "nav.tabs a.active", "Listing")
      assert has_element?(view, ~s(.pageBack[href="/aso"]))
      assert has_element?(view, ~s(a[href="/sales/apps/#{app.id}"]))
      # the default store of an Apple app is the App Store
      assert has_element?(view, ~s(nav.segmented a[aria-current=page]), "App Store")
    end

    test "all six tabs open and carry their honesty notes", %{tenant: tenant, admin: admin, app: app} do
      expectations = [
        {"analysis", "Noch keine Analyse"},
        {"suggestions", "Vorschläge werden nicht automatisch im Store veröffentlicht."},
        {"keywords", "Vorschlag – kein Suchvolumen oder Ranking bekannt"},
        {"localizations", "Keine Lokalisierungsdaten"},
        {"conversion", "Ein zeitliches Zusammentreffen, kein Beleg für eine Ursache"}
      ]

      for {tab, text} <- expectations do
        {view, _} = open(build_conn(), tenant, admin, "/aso/apps/#{app.id}?tab=#{tab}")
        html = render_async(view)
        assert html =~ text, "#{tab} should mention #{text}"
        assert has_element?(view, "nav.tabs a.active")
      end
    end

    test "store and locale are part of the URL", %{conn: conn, tenant: tenant, admin: admin, app: app} do
      {view, _} = open(conn, tenant, admin, "/aso/apps/#{app.id}?store=google_play&locale=fr-FR")
      assert has_element?(view, ~s(nav.segmented a[aria-current=page]), "Google Play")

      view |> element(~s(nav.segmented a), "App Store") |> render_click()
      {_path, query} = split(assert_patch(view))
      assert query["store"] == "apple"
      assert query["tab"] == "listing"
    end

    test "the keyword filter patches the URL", %{conn: conn, tenant: tenant, admin: admin, app: app} do
      {view, _} = open(conn, tenant, admin, "/aso/apps/#{app.id}?tab=keywords")
      view |> form("#keyword-filter", %{"category" => "use_case", "status" => "accepted"}) |> render_change()

      {_path, query} = split(assert_patch(view))
      assert %{"tab" => "keywords", "category" => "use_case", "status" => "accepted"} = query
    end

    test "the conversion tab has the period filter and keeps the tab in the URL", %{
      conn: conn,
      tenant: tenant,
      admin: admin,
      app: app
    } do
      {view, _} = open(conn, tenant, admin, "/aso/apps/#{app.id}?tab=conversion")
      assert has_element?(view, "#sales-filters")
      refute has_element?(view, ~s(input[name="apps[]"]))

      view |> form("#sales-filters", %{"country" => "ch"}) |> render_change(%{"_target" => ["country"]})
      {path, query} = split(assert_patch(view))
      assert path == "/aso/apps/#{app.id}"
      assert query["tab"] == "conversion"
      assert query["country"] == "CH"
      refute Map.has_key?(query, "apps")
    end

    test "404 for unknown, foreign and inaccessible apps", %{conn: conn, tenant: tenant, admin: admin, app: app} do
      foreign = app_fixture(TestTenants.b(), %{name: "Foreign"})
      other = app_fixture(tenant, %{name: "Other"})
      {user, _} = restricted_actor(tenant, [other.id])

      for path <- ["/aso/apps/unknown", "/aso/apps/#{foreign.id}"] do
        assert_raise ReviewRelayWeb.ReviewsLive.NotFoundError, fn ->
          conn |> log_in_user(tenant, admin) |> live(path)
        end
      end

      assert_raise ReviewRelayWeb.ReviewsLive.NotFoundError, fn ->
        build_conn() |> log_in_user(tenant, user) |> live("/aso/apps/#{app.id}")
      end
    end
  end

  describe "actions" do
    test "manual listing: validation first, then the domain's answer", %{
      conn: conn,
      tenant: tenant,
      admin: admin,
      app: app
    } do
      {view, html} = open(conn, tenant, admin, "/aso/apps/#{app.id}")
      assert html =~ "Listing von Hand eingeben oder einfügen"

      bad =
        render_hook(view, "save_listing", %{"store" => "apple", "locale" => "x y", "listing" => %{"name" => "Pulse"}})

      assert bad =~ "Gib eine gültige Sprache wie de-DE oder en-US ein."

      bad = render_hook(view, "save_listing", %{"store" => "other", "locale" => "de-DE", "listing" => %{}})
      assert bad =~ "Wähle einen Store."

      ok =
        render_hook(view, "save_listing", %{"store" => "apple", "locale" => "de-DE", "listing" => %{"name" => "Pulse"}})

      assert ok =~ "Listing gespeichert." or ok =~ "noch nicht verfügbar"
    end

    test "the manual form shows counters with the right unit per field", %{
      conn: conn,
      tenant: tenant,
      admin: admin,
      app: app
    } do
      {view, _} = open(conn, tenant, admin, "/aso/apps/#{app.id}")
      assert has_element?(view, ~s(#manual-keywords-wrap[phx-hook=AsoCounter][data-unit=bytes][data-limit="100"]))
      assert has_element?(view, ~s(#manual-name-wrap[data-unit=chars][data-limit="30"]))
    end

    test "viewers can read but every change is refused with an explanation", %{conn: conn, tenant: tenant, app: app} do
      viewer = user_with_role(tenant, "viewer")
      {view, html} = open(conn, tenant, viewer, "/aso/apps/#{app.id}")

      refute html =~ "manual-listing"
      refute has_element?(view, ~s(button[phx-click=sync]))

      for event <- ~w(sync analyze generate_keywords) do
        assert render_hook(view, event, %{}) =~ "Nur Bearbeiter und Admins können hier Daten ändern.", event
      end

      assert render_hook(view, "decide", %{"id" => "x", "decision" => "accepted"}) =~
               "Nur Bearbeiter und Admins können hier Daten ändern."
    end

    test "sync shows the domain's answer and keeps the page responsive", %{
      conn: conn,
      tenant: tenant,
      admin: admin,
      app: app
    } do
      {view, _} = open(conn, tenant, admin, "/aso/apps/#{app.id}")
      render_hook(view, "sync", %{})
      html = render_async(view)
      # the demo app has no store connection: a friendly message, no crash
      assert html =~ "keine Store-Verbindung eingerichtet"
    end

    test "analysis, decisions and keyword status show the domain's answer", %{
      conn: conn,
      tenant: tenant,
      admin: admin,
      app: app
    } do
      {view, _} = open(conn, tenant, admin, "/aso/apps/#{app.id}?tab=analysis")
      assert render_hook(view, "analyze", %{}) =~ "Es gibt noch nichts zu analysieren."

      assert render_hook(view, "decide", %{"id" => "x", "decision" => "accepted"}) =~ "flash"
      assert render_hook(view, "decide", %{"id" => "x", "decision" => "bogus"}) =~ "Die Aktion ist fehlgeschlagen."
      assert render_hook(view, "keyword_status", %{"id" => "x", "status" => "accepted"}) =~ "flash"

      assert render_hook(view, "keyword_status", %{"id" => "x", "status" => "bogus"}) =~
               "Die Aktion ist fehlgeschlagen."
    end

    test "AI actions without a configured provider say so and do not start", %{
      conn: conn,
      tenant: tenant,
      admin: admin,
      app: app
    } do
      {view, html} = open(conn, tenant, admin, "/aso/apps/#{app.id}?tab=suggestions")

      if html =~ "KI ist nicht eingerichtet" do
        assert has_element?(view, ~s(#suggest-ai-state a[href="/openai"]))
        assert has_element?(view, ~s(#suggest-form button[type=submit][disabled]))

        assert render_hook(view, "generate", %{"store" => "apple", "locale" => "de-DE", "fields" => ["name"]}) =~
                 "KI ist nicht eingerichtet. Ein Administrator kann sie in den KI-Einstellungen einrichten."

        assert render_hook(view, "localize", %{
                 "store" => "apple",
                 "from_locale" => "de-DE",
                 "to_locale" => "fr-FR",
                 "fields" => ["name"]
               }) =~
                 "KI ist nicht eingerichtet."
      end
    end

    test "generation input is validated", %{conn: conn, tenant: tenant, admin: admin, app: app} do
      {view, html} = open(conn, tenant, admin, "/aso/apps/#{app.id}?tab=suggestions")

      # with AI configured (demo mode or a provider) the form input is checked before the domain is asked
      unless html =~ "KI ist nicht eingerichtet" do
        assert render_hook(view, "generate", %{"store" => "apple", "locale" => "", "fields" => ["name"]}) =~
                 "Wähle einen Store und eine Sprache mit Listing."

        assert render_hook(view, "generate", %{"store" => "apple", "locale" => "de-DE", "fields" => ["bogus"]}) =~
                 "Wähle mindestens ein Feld."
      end
    end
  end

  defp split(url) do
    uri = URI.parse(url)
    {uri.path, URI.decode_query(uri.query || "")}
  end
end
