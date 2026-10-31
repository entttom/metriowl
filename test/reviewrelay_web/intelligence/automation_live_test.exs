defmodule ReviewRelayWeb.Intelligence.AutomationLiveTest do
  # Port of src/app/intelligence/automation/page.tsx and the /api/intelligence/automation, /api/intelligence/advanced
  # (watchlists, outage mode, guardrails) and /api/platform (approval rules) actions used on it.
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.IntelligenceFixtures
  import Ecto.Query

  alias ReviewRelay.Intelligence.VocManagement

  setup %{conn: conn} do
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    app = app_fixture(tenant, %{name: "Automation App"})
    %{conn: log_in_user(conn, tenant, admin), tenant: tenant, admin: admin, app: app}
  end

  defp audit?(tenant, event, entity_id) do
    sql_one(
      tenant,
      from(l in "audit_logs", where: l.event == ^event and l.entity_id == ^entity_id, select: count())
    ) > 0
  end

  test "renders every section for an admin", %{conn: conn} do
    {:ok, _view, html} = live(conn, "/intelligence/automation")

    for id <- ~w(triage approval-rules followups campaigns uplift watchlists outage-mode guardrails) do
      assert html =~ ~s(id="#{id}"), "section #{id} missing"
    end

    assert html =~ ~s(phx-hook="LegacyHashRedirect")
  end

  test "renders populated sections (fixed issue, campaign, outage, shared issue, guardrails, metadata)", %{
    conn: conn,
    tenant: tenant,
    app: app
  } do
    other = app_fixture(tenant, %{name: "Second App"})
    issue = known_issue_fixture(tenant, app, %{status: "fixed", fixed_version: "9.1", title: "Sync crash"})
    incident_fixture(tenant, app, %{title: "Login cluster"})
    actor = admin_actor(tenant)
    :ok = VocManagement.link_known_issue(tenant.id, issue.id, other.id, actor)
    {:ok, _} = VocManagement.start_outage(tenant.id, %{app_id: app.id, title: "Outage now"}, actor)
    :ok = VocManagement.save_guardrails(tenant.id, %{app_id: app.id, custom_rules: "x"}, actor)
    :ok = VocManagement.save_metadata(tenant.id, %{app_id: app.id, store_claims: "offline"}, actor)

    create!(tenant, ReviewRelay.Intelligence.FollowupCampaign, %{
      known_issue_id: issue.id,
      app_id: app.id,
      status: "partial",
      total_count: 3,
      draft_count: 2,
      failed_count: 1
    })

    {:ok, _view, html} = live(conn, "/intelligence/automation")
    assert html =~ "Sync crash"
    assert html =~ "9.1"
    assert html =~ "Outage now"
    assert html =~ "Login cluster"
    assert html =~ "Second App"
    assert html =~ "offline"
  end

  test "non-admins are redirected", %{tenant: tenant} do
    editor = user_fixture(tenant, %{role: "editor"})
    conn = log_in_user(build_conn(), tenant, editor)
    assert {:error, {:redirect, %{to: "/"}}} = live(conn, "/intelligence/automation")
  end

  test "creates, updates and deletes a triage rule", %{conn: conn, tenant: tenant, app: app} do
    {:ok, view, _html} = live(conn, "/intelligence/automation")

    html =
      render_submit(view, "intel", %{
        "endpoint" => "automation",
        "action" => "triage_save",
        "name" => "Crash reviews",
        "appId" => app.id,
        "maxRating" => "2",
        "priority" => "high",
        "route" => "development",
        "enabled" => "1"
      })

    assert html =~ "Triage-Regel wurde angelegt."

    rule =
      sql_one(tenant, from(r in "triage_rules", where: r.name == "Crash reviews", select: %{id: r.id, route: r.route}))

    assert rule.route == "development"
    assert audit?(tenant, "triage_rule.created", rule.id)
    assert html =~ "Crash reviews"

    html =
      render_submit(view, "intel", %{
        "endpoint" => "automation",
        "action" => "triage_save",
        "ruleId" => rule.id,
        "name" => "Crash reviews (edited)",
        "priority" => "urgent",
        "route" => "support",
        "enabled" => "1"
      })

    assert html =~ "Triage-Regel wurde gespeichert."
    assert sql_one(tenant, from(r in "triage_rules", where: r.id == ^rule.id, select: r.priority)) == "urgent"
    assert audit?(tenant, "triage_rule.updated", rule.id)

    html =
      render_submit(view, "intel", %{
        "endpoint" => "automation",
        "action" => ["triage_save", "triage_delete"],
        "ruleId" => rule.id
      })

    assert html =~ "Triage-Regel wurde gelöscht."
    refute sql_one(tenant, from(r in "triage_rules", where: r.id == ^rule.id, select: r.id))
  end

  test "triage rule validation error is flashed (min > max rating)", %{conn: conn, tenant: tenant} do
    {:ok, view, _html} = live(conn, "/intelligence/automation")

    html =
      render_submit(view, "intel", %{
        "endpoint" => "automation",
        "action" => "triage_save",
        "name" => "Broken",
        "minRating" => "4",
        "maxRating" => "2"
      })

    assert html =~ "Minimale Bewertung darf nicht größer als maximale Bewertung sein."
    refute sql_one(tenant, from(r in "triage_rules", where: r.name == "Broken", select: r.id))
  end

  test "saves and deletes an approval rule", %{conn: conn, tenant: tenant} do
    {:ok, view, _html} = live(conn, "/intelligence/automation")

    html =
      render_submit(view, "intel", %{
        "endpoint" => "platform",
        "action" => "approval_save",
        "name" => "Editors need approval",
        "maxRating" => "2",
        "authorRole" => "editor",
        "requireAdmin" => "1",
        "enabled" => "1"
      })

    assert html =~ "Freigaberegel gespeichert."
    assert html =~ "Editors need approval"
    id = sql_one(tenant, from(p in "approval_policies", where: p.name == "Editors need approval", select: p.id))
    assert audit?(tenant, "approval_policy.created", id)

    html =
      render_submit(view, "intel", %{"endpoint" => "platform", "action" => "approval_delete", "policyId" => id})

    assert html =~ "Freigaberegel gelöscht."
    refute sql_one(tenant, from(p in "approval_policies", where: p.id == ^id, select: p.id))
  end

  test "saves a watchlist and deletes it with the _id form field", %{conn: conn, tenant: tenant, app: app} do
    {:ok, view, _html} = live(conn, "/intelligence/automation")

    html =
      render_submit(view, "intel", %{
        "endpoint" => "advanced",
        "action" => "watchlist_save",
        "appId" => app.id,
        "topic" => "Login after 4.2",
        "keywords" => "login, anmelden;auth",
        "severity" => "critical",
        "active" => "1"
      })

    assert html =~ "Release-Watchlist gespeichert."

    w =
      sql_one(
        tenant,
        from(w in "release_watchlists", where: w.topic == "Login after 4.2", select: %{id: w.id, k: w.keywords_json})
      )

    assert Jason.decode!(w.k) == ["login", "anmelden", "auth"]

    html = render_submit(view, "intel", %{"endpoint" => "advanced", "action" => "watchlist_delete", "_id" => w.id})
    assert html =~ "Watchlist gelöscht."
    refute sql_one(tenant, from(x in "release_watchlists", where: x.id == ^w.id, select: x.id))
  end

  test "starts outage mode once per app", %{conn: conn, tenant: tenant, app: app} do
    {:ok, view, _html} = live(conn, "/intelligence/automation")

    params = %{
      "endpoint" => "advanced",
      "action" => "outage_start",
      "appId" => app.id,
      "title" => "Login outage",
      "slaHours" => "2"
    }

    assert render_submit(view, "intel", params) =~ "Outage Mode aktiviert."

    assert sql_one(
             tenant,
             from(o in "outage_modes", where: o.app_id == ^app.id and o.status == "active", select: o.sla_hours)
           ) == 2

    assert render_submit(view, "intel", params) =~ "Für diese App ist bereits ein Outage Mode aktiv."
  end

  test "saves guardrails of an app", %{conn: conn, tenant: tenant, app: app} do
    {:ok, view, _html} = live(conn, "/intelligence/automation")

    html =
      render_submit(view, "intel", %{
        "endpoint" => "advanced",
        "action" => "guardrails_save",
        "appId" => app.id,
        "medicalClaims" => "1",
        "refundPromises" => "1",
        "customRules" => "forbid: lifetime"
      })

    assert html =~ "Policy-Guardrails gespeichert."

    row =
      sql_one(
        tenant,
        from(g in "policy_guardrails",
          where: g.app_id == ^app.id,
          select: %{m: g.medical_claims, r: g.refund_promises, g: g.guarantee_promises, c: g.custom_rules}
        )
      )

    assert row == %{m: true, r: true, g: false, c: "forbid: lifetime"}
  end

  test "follow-up campaign needs a fixed known issue", %{conn: conn, tenant: tenant, app: app} do
    issue = known_issue_fixture(tenant, app, %{status: "investigating"})
    {:ok, view, _html} = live(conn, "/intelligence/automation")

    html =
      render_submit(view, "intel", %{
        "endpoint" => "automation",
        "action" => "followup_create",
        "knownIssueId" => issue.id
      })

    assert html =~ "Follow-up-Kampagnen sind erst möglich, wenn das Known Issue als Fixed markiert ist."
  end
end
