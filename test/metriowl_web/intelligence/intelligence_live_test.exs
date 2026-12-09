defmodule MetriOwlWeb.Intelligence.IntelligenceLiveTest do
  use MetriOwlWeb.ConnCase, async: false

  import Ecto.Query
  import MetriOwl.IntelligenceFixtures

  alias MetriOwl.Intelligence.{Incident, KnownIssue}

  setup %{conn: conn} do
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    app = app_fixture(tenant, %{name: "Alpha"})
    %{conn: log_in_user(conn, tenant, admin), tenant: tenant, admin: admin, app: app}
  end

  defp read(tenant, resource), do: Ash.read!(resource, MetriOwl.Tenancy.system_opts(tenant.id))

  describe "/intelligence" do
    test "renders all four tabs for an admin", %{conn: conn, tenant: tenant, app: app} do
      incident_fixture(tenant, app, %{title: "Login · Version 2.0", severity: "critical", review_count: 6})
      known_issue_fixture(tenant, app, %{title: "Login broken"})

      {:ok, view, html} = live(conn, "/intelligence")
      # German is the default locale (texts from priv/gettext/de/LC_MESSAGES/intelligence.po).
      assert html =~ "Probleme &amp; Releases"
      assert html =~ "Aktive Incidents"
      assert html =~ "Login · Version 2.0"
      assert html =~ "Login broken"
      assert html =~ ~s(id="known-issues")

      for tab <- ~w(releases signals status) do
        html = view |> element(~s(a[href="/intelligence?tab=#{tab}"])) |> render_click()
        assert html =~ "ixSection"
      end

      assert render(view) =~ ~s(id="anomalies")
    end

    test "the known issue form carries the texts for app users and keeps them when a form omits them", %{
      conn: conn,
      tenant: tenant,
      app: app
    } do
      {:ok, view, _html} = live(conn, "/intelligence")

      view
      |> form("form[phx-submit=intel]:has(input[value=known_issue_create])", %{
        "appId" => app.id,
        "title" => "Login loop",
        "publicText" => "We are on it",
        "resolvedText" => "Fixed"
      })
      |> render_submit()

      assert [%{public_text: "We are on it", resolved_text: "Fixed"} = issue] = read(tenant, KnownIssue)

      render_submit(view, "intel", %{
        "endpoint" => "intelligence",
        "action" => "known_issue_update",
        "knownIssueId" => issue.id,
        "title" => "Login loop",
        "status" => "investigating"
      })

      assert [%{public_text: "We are on it", resolved_text: "Fixed"}] = read(tenant, KnownIssue)
    end

    test "empty state without apps", %{conn: conn, tenant: tenant, app: app} do
      Ash.destroy!(app, MetriOwl.Tenancy.system_opts(tenant.id))
      {:ok, _view, html} = live(conn, "/intelligence")
      assert html =~ "emptyState"
      assert html =~ "/onboarding"
    end

    test "admin creates and updates a known issue, incident actions write audit entries", %{
      conn: conn,
      tenant: tenant,
      app: app
    } do
      {:ok, view, _html} = live(conn, "/intelligence")

      view
      |> form("form[phx-submit=intel]:has(input[value=known_issue_create])", %{
        "appId" => app.id,
        "title" => "Crash on start",
        "severity" => "critical",
        "status" => "investigating"
      })
      |> render_submit()

      assert [%{title: "Crash on start", severity: "critical"} = issue] = read(tenant, KnownIssue)

      render_submit(view, "intel", %{
        "endpoint" => "intelligence",
        "action" => "known_issue_update",
        "knownIssueId" => issue.id,
        "title" => "Crash on start",
        "status" => "fixed",
        "fixedVersion" => "2.1"
      })

      assert [%{status: "fixed", fixed_version: "2.1", resolved_at: %DateTime{}}] = read(tenant, KnownIssue)

      incident = incident_fixture(tenant, app, %{title: "Sync"})

      render_submit(view, "intel", %{
        "endpoint" => "intelligence",
        "action" => "incident_monitor",
        "incidentId" => incident.id
      })

      render_submit(view, "intel", %{
        "endpoint" => "intelligence",
        "action" => "incident_promote",
        "incidentId" => incident.id
      })

      incident = Ash.get!(Incident, incident.id, MetriOwl.Tenancy.system_opts(tenant.id))
      assert incident.status == "monitoring"
      assert incident.known_issue_id

      html =
        render_submit(view, "intel", %{
          "endpoint" => "intelligence",
          "action" => "incident_resolve",
          "incidentId" => incident.id
        })

      assert html =~ "Incident wurde erledigt."

      events =
        tenant.id
        |> MetriOwl.Intelligence.Util.all(from(l in "audit_logs", where: l.entity_id == ^incident.id, select: l.event))

      assert "incident.status_changed" in events
      assert "incident.promoted_to_known_issue" in events
    end

    test "validation errors are shown as flash", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/intelligence")

      html =
        render_submit(view, "intel", %{
          "endpoint" => "intelligence",
          "action" => "known_issue_create",
          "appId" => "",
          "title" => ""
        })

      assert html =~ "App und Titel sind erforderlich."
    end

    test "decision and evidence pack from the incidents tab", %{conn: conn, tenant: tenant, app: app} do
      incident = incident_fixture(tenant, app)
      {:ok, view, _html} = live(conn, "/intelligence")

      render_submit(view, "intel", %{
        "endpoint" => "advanced",
        "action" => "decision",
        "entityType" => "incident",
        "entityId" => incident.id,
        "decision" => "planned",
        "rationale" => "Next sprint"
      })

      html =
        render_submit(view, "intel", %{
          "endpoint" => "advanced",
          "action" => "evidence_pack",
          "entityType" => "incident",
          "entityId" => incident.id
        })

      assert html =~ "Evidence Pack erzeugt."
      assert [%{decision: "planned"}] = read(tenant, MetriOwl.Intelligence.ProductDecision)
      assert [%{entity_type: "incident"}] = read(tenant, MetriOwl.Intelligence.EvidencePack)
      assert html =~ "Next sprint"
    end

    test "viewer sees incidents but may not change them", %{tenant: tenant, app: app} do
      incident = incident_fixture(tenant, app, %{title: "Visible incident"})
      viewer = user_fixture(tenant, %{role: "viewer"})
      conn = log_in_user(build_conn(), tenant, viewer)

      {:ok, view, html} = live(conn, "/intelligence")
      assert html =~ "Visible incident"
      refute html =~ "incident_resolve"

      html =
        render_submit(view, "intel", %{
          "endpoint" => "intelligence",
          "action" => "incident_resolve",
          "incidentId" => incident.id
        })

      assert html =~ "Keine Berechtigung"
      assert Ash.get!(Incident, incident.id, MetriOwl.Tenancy.system_opts(tenant.id)).status == "open"
    end

    test "restricted user only sees incidents of accessible apps", %{tenant: tenant, app: app} do
      other = app_fixture(tenant, %{name: "Beta"})
      incident_fixture(tenant, app, %{title: "Alpha incident"})
      incident_fixture(tenant, other, %{title: "Beta incident"})
      user = restricted_user(tenant, [app.id])

      {:ok, _view, html} = live(log_in_user(build_conn(), tenant, user), "/intelligence")
      assert html =~ "Alpha incident"
      refute html =~ "Beta incident"
    end

    test "restricted user: the watchlist count only covers accessible apps", %{tenant: tenant, app: app} do
      other = app_fixture(tenant, %{name: "Beta"})

      for target <- [other, other] do
        create!(tenant, MetriOwl.Intelligence.ReleaseWatchlist, %{
          app_id: target.id,
          topic: "Login",
          keywords_json: ~s(["login"]),
          severity: "warning",
          active: true
        })
      end

      user = restricted_user(tenant, [app.id])
      {:ok, _view, html} = live(log_in_user(build_conn(), tenant, user), "/intelligence?tab=signals")
      refute html =~ "2 aktive Watchlists"
      assert html =~ "Noch keine Watchlist angelegt."
    end

    test "status tab: anomaly state change and run", %{conn: conn, tenant: tenant, app: app} do
      signal =
        create!(tenant, MetriOwl.Intelligence.AbuseSignal, %{
          app_id: app.id,
          window_start: "a",
          window_end: "b",
          signal_type: "rating_spike",
          score: 70.0,
          severity: "warning",
          summary:
            "Ungewöhnlicher Anstieg negativer Reviews erkannt; dies ist ein Anomalie-Signal und kein Beweis für Manipulation.",
          evidence_json: "{}",
          state: "open"
        })

      {:ok, view, html} = live(conn, "/intelligence?tab=status")
      assert html =~ "Ungewöhnlicher Anstieg"

      render_submit(view, "intel", %{
        "endpoint" => "operations",
        "action" => "abuse_state",
        "_id" => signal.id,
        "state" => "dismissed"
      })

      assert [%{state: "dismissed"}] = read(tenant, MetriOwl.Intelligence.AbuseSignal)

      assert render_submit(view, "intel", %{"endpoint" => "operations", "action" => "abuse_run"}) =~
               "Anomalieprüfung abgeschlossen"
    end

    test "signals tab: competitor save, pause and delete", %{conn: conn, tenant: tenant} do
      {:ok, view, _html} = live(conn, "/intelligence?tab=signals")

      html =
        render_submit(view, "intel", %{
          "endpoint" => "advanced",
          "action" => "competitor_save",
          "name" => "Rival",
          "appleId" => "123456",
          "country" => "at",
          "enabled" => "1"
        })

      assert html =~ "Rival"
      [competitor] = read(tenant, MetriOwl.Intelligence.CompetitorApp)

      assert render_submit(view, "intel", %{
               "endpoint" => "advanced",
               "action" => "competitor_save",
               "name" => "Rival",
               "appleId" => "abc"
             }) =~
               "Name und numerische Apple-App-ID sind erforderlich."

      render_submit(view, "intel", %{"endpoint" => "advanced", "action" => "competitor_delete", "_id" => competitor.id})
      assert read(tenant, MetriOwl.Intelligence.CompetitorApp) == []
    end
  end

  describe "/intelligence/incidents/:id" do
    test "shows the investigation page with timeline", %{conn: conn, tenant: tenant, app: app} do
      incident =
        incident_fixture(tenant, app, %{
          title: "Crash cluster",
          summary: "3 negative Reviews in den letzten 7 Tagen · Ø 1,33 Sterne · Version noch nicht zugeordnet."
        })

      review = review_fixture(tenant, app, %{rating: 1, title: "Crashes"})

      MetriOwl.Intelligence.Util.insert_ignore(tenant.id, "incident_reviews", [
        %{id: Ash.UUID.generate(), incident_id: incident.id, review_id: review.id, created_at: DateTime.utc_now()}
      ])

      {:ok, view, html} = live(conn, "/intelligence/incidents/#{incident.id}")
      assert html =~ "Crash cluster"
      assert html =~ "1★ Crashes"
      assert html =~ "ixTimeline"

      assert render_submit(view, "intel", %{
               "endpoint" => "intelligence",
               "action" => "incident_monitor",
               "incidentId" => incident.id
             }) =~
               "Incident wird beobachtet."
    end

    test "incidents of inaccessible apps and other tenants are not found", %{tenant: tenant, app: app} do
      other = app_fixture(tenant)
      incident = incident_fixture(tenant, other)
      user = restricted_user(tenant, [app.id])

      assert_raise Ash.Error.Query.NotFound, fn ->
        live(log_in_user(build_conn(), tenant, user), "/intelligence/incidents/#{incident.id}")
      end

      tenant_b = TestTenants.b()
      conn_b = log_in_user(build_conn(), tenant_b, TestTenants.admin(tenant_b))

      assert_raise Ash.Error.Query.NotFound, fn -> live(conn_b, "/intelligence/incidents/#{incident.id}") end
    end
  end

  describe "legacy redirects" do
    test "operations, platform, insights and advanced", %{conn: conn} do
      assert redirected_to(get(conn, "/operations?x=1&tab=foo"), 308) == "/intelligence?x=1&tab=status"
      assert redirected_to(get(conn, "/platform"), 308) == "/settings"
      assert redirected_to(get(conn, "/platform?a=b"), 308) == "/settings?a=b"
      assert redirected_to(get(conn, "/insights?tab=team&y=2"), 308) == "/analytics?y=2&tab=team"
      assert redirected_to(get(conn, "/insights"), 308) == "/analytics?tab=reports"
      assert redirected_to(get(conn, "/intelligence/advanced?tab=roadmap&q=1")) == "/feedback?tab=features&q=1"
      assert redirected_to(get(conn, "/intelligence/advanced?tab=config")) == "/intelligence/automation#watchlists"
      assert redirected_to(get(conn, "/intelligence/advanced")) == "/intelligence?tab=signals"

      referer = conn |> put_req_header("referer", "https://metriowl.test/intelligence?tab=releases")
      assert redirected_to(get(referer, "/intelligence/advanced")) == "/intelligence?tab=releases"

      referer = conn |> put_req_header("referer", "https://metriowl.test/intelligence/incidents/abc-1")
      assert redirected_to(get(referer, "/intelligence/advanced")) == "/intelligence/incidents/abc-1"
    end
  end
end
