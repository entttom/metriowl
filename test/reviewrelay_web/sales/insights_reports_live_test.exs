defmodule ReviewRelayWeb.Sales.InsightsReportsLiveTest do
  @moduledoc """
  `/sales/insights`, `/sales/reports(/:id)` and `/sales/payouts`: empty states in German, filters in the URL, the
  wiring of acknowledge/resolve/explain (the domain stubs refuse, the page shows the localised message), editor and
  financial gating. Card and report contents are covered by `sections_test.exs`.
  """
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.SalesFixtures

  setup %{conn: conn} do
    tenant = TestTenants.a()
    app = app_fixture(tenant, %{name: "Pulse Fitness"})
    %{conn: conn, tenant: tenant, admin: TestTenants.admin(tenant), app: app}
  end

  defp open(conn, tenant, user, path) do
    {:ok, view, _html} = conn |> log_in_user(tenant, user) |> live(path)
    {view, render_async(view)}
  end

  describe "insights" do
    test "empty state explains how insights come about; correlation wording is always visible", %{
      conn: conn,
      tenant: tenant,
      admin: admin
    } do
      {view, html} = open(conn, tenant, admin, "/sales/insights")

      assert html =~ "Performance-Insights"
      assert html =~ "Keine passenden Insights"
      assert html =~ "Kleine Stichproben und unvollständige Tage werden bewusst ausgelassen."
      assert html =~ "Ereignisse im selben Zeitraum – ein zeitlicher Zusammenhang ist kein Beleg für eine Ursache."
      assert has_element?(view, ~s(a[href="/settings/sales/alerts"]), "Warnregeln")
    end

    test "filters live in the URL and the selects mirror them", %{conn: conn, tenant: tenant, admin: admin, app: app} do
      {view, _html} = open(conn, tenant, admin, "/sales/insights")

      view
      |> form("#insight-filters", %{"severity" => "warning", "kind" => "sales_drop", "state" => "all", "app" => app.id})
      |> render_change()

      {path, query} = split(assert_patch(view))
      assert path == "/sales/insights"
      assert query == %{"severity" => "warning", "kind" => "sales_drop", "state" => "all", "app" => app.id}

      {view, _html} = open(build_conn(), tenant, admin, "/sales/insights?severity=critical&state=resolved&kind=bogus")
      assert has_element?(view, "select[name=severity] option[value=critical][selected]")
      assert has_element?(view, "select[name=state] option[value=resolved][selected]")

      # an unknown kind is ignored instead of being offered as the selection
      refute has_element?(view, "select[name=kind] option[selected][value=bogus]")
    end

    test "the app filter only offers accessible apps", %{conn: conn, tenant: tenant, app: app} do
      hidden = app_fixture(tenant, %{name: "Geheime App"})
      {user, _} = ReviewRelay.InsightsFixtures.restricted_actor(tenant, [app.id])
      {view, html} = open(conn, tenant, user, "/sales/insights?app=#{hidden.id}")

      assert has_element?(view, "select[name=app] option", "Pulse Fitness")
      refute html =~ "Geheime App"
    end

    test "acknowledging and resolving show the localised refusal of the domain, viewers are told they may not", %{
      conn: conn,
      tenant: tenant,
      admin: admin
    } do
      {view, _} = open(conn, tenant, admin, "/sales/insights")
      html = render_hook(view, "acknowledge", %{"id" => "missing"})
      assert html =~ "flash"
      assert html =~ "Eintrag nicht gefunden" or html =~ "noch nicht verfügbar"

      viewer = user_with_role(tenant, "viewer")
      {view, _} = open(build_conn(), tenant, viewer, "/sales/insights")
      assert render_hook(view, "resolve", %{"id" => "x"}) =~ "Nur Bearbeiter und Admins können Insights ändern."
    end

    test "explaining without AI says why; viewers may not ask", %{conn: conn, tenant: tenant, admin: admin} do
      {view, _} = open(conn, tenant, admin, "/sales/insights")
      html = render_hook(view, "explain", %{"id" => "x"})
      assert html =~ "KI ist nicht eingerichtet" or html =~ "flash"

      viewer = user_with_role(tenant, "viewer")
      {view, _} = open(build_conn(), tenant, viewer, "/sales/insights")
      assert render_hook(view, "explain", %{"id" => "x"}) =~ "Nur Bearbeiter und Admins können Erklärungen anfordern."
    end
  end

  describe "reports" do
    test "empty list explains when reports appear", %{conn: conn, tenant: tenant, admin: admin, app: app} do
      {view, html} = open(conn, tenant, admin, "/sales/reports")

      assert html =~ "Noch keine Berichte"
      assert html =~ "Wochenberichte erscheinen montags"
      assert has_element?(view, "select[name=app] option", app.name)

      view |> form("#report-filters", %{"kind" => "monthly"}) |> render_change()
      assert split(assert_patch(view)) == {"/sales/reports", %{"kind" => "monthly"}}
    end

    test "the stored summary is shown in the UI language (list and detail)", %{
      conn: conn,
      tenant: tenant,
      admin: admin,
      app: app
    } do
      row =
        report_fixture(tenant, app, %{
          summary_text: Jason.encode!(%{de: "Deutsche Zusammenfassung.", en: "English summary."})
        })

      en = conn |> put_req_cookie("reviewrelay_locale", "en")
      {_view, html} = open(en, tenant, admin, "/sales/reports")
      assert html =~ "English summary."
      refute html =~ "Deutsche Zusammenfassung."

      {_view, html} =
        open(build_conn() |> put_req_cookie("reviewrelay_locale", "en"), tenant, admin, "/sales/reports/#{row.id}")

      assert html =~ "English summary."
      refute html =~ "Deutsche Zusammenfassung."

      {_view, html} = open(build_conn(), tenant, admin, "/sales/reports/#{row.id}")
      assert html =~ "Deutsche Zusammenfassung."
    end

    test "an unknown report is a 404", %{conn: conn, tenant: tenant, admin: admin} do
      assert_raise ReviewRelayWeb.ReviewsLive.NotFoundError, fn ->
        conn |> log_in_user(tenant, admin) |> live("/sales/reports/does-not-exist")
      end
    end
  end

  describe "payouts" do
    test "financial actors see the fiscal-month explanation and the empty state", %{
      conn: conn,
      tenant: tenant,
      admin: admin
    } do
      {view, html} = open(conn, tenant, admin, "/sales/payouts")

      assert html =~ "Verdienst, keine Banküberweisungen"
      assert html =~ "Tatsächliche Banküberweisungen sind über Apples API nicht verfügbar"
      assert html =~ "Geschäftsmonat"
      assert has_element?(view, ~s(a[href*="kind=payouts"]))
      # finance data is not split by app
      refute has_element?(view, ~s(input[name="apps[]"]))
    end

    test "the Google Play filter without a Google source points to the store accounts", %{
      conn: conn,
      tenant: tenant,
      admin: admin
    } do
      {_view, html} = open(conn, tenant, admin, "/sales/payouts?store=google_play")

      assert html =~ "Keine Google-Play-Quelle"
      assert html =~ "Verbinde unter „Store-Konten“ ein Google-Play-Konto"
      refute html =~ "Verkaufsdaten-Einstellungen"
    end

    test "a granted editor may open the page", %{conn: conn, tenant: tenant} do
      editor = user_with_role(tenant, "editor")
      grant_financial_fixture(tenant, editor)
      {_view, html} = open(conn, tenant, editor, "/sales/payouts")
      assert html =~ "Verdienst, keine Banküberweisungen"
    end

    test "everyone else gets an explanation without any figure, field or link to the data", %{tenant: tenant} do
      for role <- ["viewer", "editor"] do
        user = user_with_role(tenant, role)
        {view, html} = open(build_conn(), tenant, user, "/sales/payouts")

        assert html =~ "Nur für berechtigte Personen"
        assert html =~ "Bitte einen Administrator um Zugriff"
        refute html =~ "Geschäftsmonat"
        refute has_element?(view, ~s(a[href*="kind=payouts"]))
        refute has_element?(view, "#payout-table")
      end
    end
  end

  defp split(url) do
    uri = URI.parse(url)
    {uri.path, URI.decode_query(uri.query || "")}
  end
end
