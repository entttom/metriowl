defmodule ReviewRelayWeb.Insights.AnalystLiveTest do
  @moduledoc "Analyst page (/intelligence/analyst) and the events of the former POST /api/intelligence/analyst."
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.InsightsFixtures

  alias ReviewRelay.Public.EvidenceSharing

  setup %{conn: conn} do
    tenant = TestTenants.a()
    app!(tenant, "al-a", "Alpha Analyst")
    app!(tenant, "al-b", "Beta Secret")
    review!(tenant, "al-a", "al-1", rating: 1, title: "Sync kaputt", body: "Sync geht nicht. Wie kann ich das beheben?")
    review!(tenant, "al-b", "al-2", rating: 1, title: "Geheim", body: "Sync auch kaputt")
    now = NaiveDateTime.utc_now()

    sql!(
      tenant,
      "INSERT INTO knowledge_facts (id,app_id,fact_key,value,source_type,confidence,created_at,updated_at) VALUES ('al-f1','al-a','support.sla','Support antwortet in 24h','manual',90,$1,$1),('al-f2','al-b','secret','Nur für Beta','manual',90,$1,$1)",
      [now]
    )

    %{tenant: tenant, conn: init_test_session(conn, %{}), admin: TestTenants.admin(tenant)}
  end

  test "search mode lists matching reviews of accessible apps only", %{conn: conn, tenant: tenant} do
    {user, _actor} = restricted_actor(tenant, ["al-a"])
    {:ok, view, html} = conn |> log_in_user(tenant, user) |> live("/intelligence/analyst?mode=search&q=sync")

    assert html =~ "Sync kaputt"
    refute html =~ "Geheim"
    refute html =~ "Nur für Beta"
    assert html =~ "Support antwortet in 24h"
    refute has_element?(view, "#analyst-tools")
    refute has_element?(view, "button[phx-click=refresh]")
  end

  test "asking patches the URL and renders the (fallback) answer with evidence", %{
    conn: conn,
    tenant: tenant,
    admin: admin
  } do
    {:ok, view, _html} = conn |> log_in_user(tenant, admin) |> live("/intelligence/analyst")

    view |> form("#analyst-ask", %{"q" => "Sync"}) |> render_submit(%{"mode" => "analyst"})
    assert_patched(view, "/intelligence/analyst?q=Sync&mode=analyst")
    html = render(view)
    assert html =~ "ixAnswer"
    assert html =~ "Antwort"
    assert html =~ "Deterministische Fallback-Antwort"
    assert has_element?(view, ~s(.ixChips a.badge[href="/reviews/al-1"]))
  end

  test "admins save and reject facts, run simulations and refresh analyses", %{conn: conn, tenant: tenant, admin: admin} do
    {:ok, view, _html} = conn |> log_in_user(tenant, admin) |> live("/intelligence/analyst")

    view
    |> form("#fact-form", %{
      "appId" => "al-a",
      "factKey" => "release.cadence",
      "value" => "Monatliche Releases",
      "confidence" => "80"
    })
    |> render_submit()

    assert render(view) =~ "Monatliche Releases"
    assert value!(tenant, "SELECT confidence FROM knowledge_facts WHERE fact_key='release.cadence'") == 80

    view |> element(~s(button[phx-click=fact_reject][phx-value-id="al-f1"])) |> render_click()
    assert value!(tenant, "SELECT status FROM knowledge_facts WHERE id='al-f1'") == "rejected"
    refute render(view) =~ "Support antwortet in 24h"

    view |> form("#policy-sim-form", %{"appId" => "al-a", "maxRating" => "2"}) |> render_submit()
    view |> form("#sla-sim-form", %{"appId" => "al-a", "hours" => "6"}) |> render_submit()
    assert value!(tenant, "SELECT COUNT(*) FROM simulation_runs") == 2
    assert render(view) =~ "ixRows"

    view |> element("button[phx-click=refresh]") |> render_click()
    assert value!(tenant, "SELECT COUNT(*) FROM audit_logs WHERE event='intelligence.analyst_refresh'") == 1
    assert value!(tenant, "SELECT COUNT(*) FROM app_health_scores") == 2
  end

  test "viewers cannot use admin events", %{conn: conn, tenant: tenant} do
    {user, _actor} = restricted_actor(tenant, ["al-a"])
    {:ok, view, _html} = conn |> log_in_user(tenant, user) |> live("/intelligence/analyst")

    render_hook(view, "fact_save", %{"factKey" => "x", "value" => "y"})
    render_hook(view, "fact_reject", %{"id" => "al-f1"})
    render_hook(view, "policy_sim", %{"appId" => "al-a"})
    render_hook(view, "refresh", %{})

    assert value!(tenant, "SELECT COUNT(*) FROM knowledge_facts WHERE fact_key='x'") == 0
    assert value!(tenant, "SELECT status FROM knowledge_facts WHERE id='al-f1'") == "current"
    assert value!(tenant, "SELECT COUNT(*) FROM simulation_runs") == 0
  end

  test "evidence share links: create once-visible link, revoke all links of the pack", %{
    conn: conn,
    tenant: tenant,
    admin: admin
  } do
    sql!(
      tenant,
      "INSERT INTO evidence_packs (id,app_id,entity_type,entity_id,title,body_json,created_at) VALUES ('al-pack','al-a','incident','i1','Sync Pack','{}',$1)",
      [NaiveDateTime.utc_now()]
    )

    {:ok, view, _html} = conn |> log_in_user(tenant, admin) |> live("/intelligence/analyst")

    html =
      view
      |> form("#share-form", %{"evidencePackId" => "al-pack", "password" => "geheim"})
      |> render_submit(%{"action" => "share_create"})

    assert html =~ "/share/evidence/tenant-a/rrshare_"

    # The Public resolver accepts the link created here (Argon2id hash in password_hash).
    [token] = Regex.run(~r/rrshare_[A-Za-z0-9_-]+/, html)
    assert %{status: :password_required} = EvidenceSharing.resolve(tenant.id, token)
    assert %{status: :password_invalid} = EvidenceSharing.resolve(tenant.id, token, "falsch", "1.2.3.4")
    assert %{status: :ok} = EvidenceSharing.resolve(tenant.id, token, "geheim", "1.2.3.4")

    [link] = sql!(tenant, "SELECT * FROM evidence_share_links WHERE evidence_pack_id='al-pack'")
    assert String.starts_with?(link["password_hash"], "$argon2id$")
    assert byte_size(link["token_hash"]) == 64

    view |> form("#share-form", %{"evidencePackId" => "al-pack"}) |> render_submit(%{"action" => "share_revoke"})
    assert value!(tenant, "SELECT COUNT(*) FROM evidence_share_links WHERE revoked_at IS NULL") == 0
    refute render(view) =~ "rrshare_"

    html =
      view
      |> form("#share-form", %{"evidencePackId" => "al-pack", "expiresAt" => "2020-01-01T10:00"})
      |> render_submit(%{"action" => "share_create"})

    refute html =~ "rrshare_"
    assert value!(tenant, "SELECT COUNT(*) FROM evidence_share_links") == 1
  end

  test "no accessible apps: empty state instead of tenant-wide data", %{conn: conn, tenant: tenant} do
    {user, _actor} = restricted_actor(tenant, [])
    {:ok, view, html} = conn |> log_in_user(tenant, user) |> live("/intelligence/analyst?q=sync")
    refute html =~ "Sync kaputt"
    refute has_element?(view, "#analyst-ask")
    assert has_element?(view, ".emptyState")
  end
end
