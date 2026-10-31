defmodule ReviewRelay.DemoSeedTest do
  # The demo seed end to end (`mix reviewrelay.demo_seed`): counts per key table and every main page rendered as the
  # demo admin after a real password sign-in. Runs in the normal suite (a few seconds).
  use ReviewRelayWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias ReviewRelay.{DemoSeed, Repo, Tenancy}

  @moduletag timeout: 300_000

  @admin_pages ~w(/ /reviews /reviews/inbox-zero /reviews/views /notifications /notification-settings /intelligence
    /intelligence/advanced /intelligence/analyst /intelligence/automation /feedback /analytics /insights /operations
    /platform /approvals /templates /apps /connections /users /activity /settings /settings/api /settings/sso
    /settings/delivery /settings/backups /settings/support /settings/google-play /telegram /openai /github /security
    /onboarding)

  setup do
    %{tenant: tenant, counts: counts, reviews: reviews} = DemoSeed.run()
    %{tenant: tenant, counts: counts, reviews: reviews}
  end

  test "seeds coherent demo data in every key table", %{tenant: tenant, counts: counts, reviews: reviews} do
    assert reviews > 190
    assert counts["apps"] == 3
    assert counts["users"] == 3
    assert counts["reviews"] == reviews

    minimums = %{
      "review_drafts" => 50,
      "review_notes" => 20,
      "review_label_assignments" => 120,
      "review_triage_state" => 20,
      "review_escalations" => 4,
      "review_revisions" => 1,
      "review_translations" => 5,
      "quality_gate_results" => 5,
      "known_issues" => 5,
      "known_issue_app_links" => 1,
      "incidents" => 3,
      "incident_reviews" => 10,
      "incident_intelligence" => 3,
      "feature_requests" => 3,
      "feedback_sources" => 3,
      "feedback_items" => 12,
      "feedback_links" => 3,
      "competitor_apps" => 2,
      "competitor_reviews" => 20,
      "followup_campaigns" => 1,
      "release_watchlists" => 2,
      "outage_modes" => 1,
      "policy_guardrails" => 3,
      "release_notes" => 7,
      "release_risk_scores" => 3,
      "release_gates" => 1,
      "notifications" => 50,
      "audit_logs" => 100,
      "insight_reports" => 5,
      "knowledge_nodes" => 100,
      "knowledge_edges" => 100,
      "executive_briefs" => 1,
      "board_packs" => 1,
      "app_health_scores" => 3,
      "ai_usage" => 100,
      "brand_rules" => 6,
      "response_style_suggestions" => 3,
      "webhook_endpoints" => 1,
      "support_handoffs" => 1,
      "evidence_packs" => 1,
      "saved_review_views" => 4,
      "response_templates" => 5,
      "triage_rules" => 5,
      "triage_rule_applications" => 10,
      "product_decisions" => 3
    }

    for {table, minimum} <- minimums do
      assert counts[table] >= minimum, "#{table}: expected at least #{minimum}, got #{counts[table]}"
    end

    prefix = Tenancy.prefix(tenant.id)
    statuses = Repo.query!("SELECT DISTINCT status FROM #{prefix}.reviews").rows |> List.flatten()

    for status <-
          ~w(new notified draft_ready awaiting_approval pending_publish published snoozed ignored no_reply imported error),
        do: assert(status in statuses, "missing review status #{status}")

    drafts = Repo.query!("SELECT DISTINCT status FROM #{prefix}.review_drafts").rows |> List.flatten()
    for status <- ~w(draft awaiting_approval approved submitted rejected consumed), do: assert(status in drafts)

    languages = Repo.query!("SELECT DISTINCT detected_language FROM #{prefix}.reviews").rows |> List.flatten()
    assert Enum.sort(languages) == ~w(de en es fr)

    gates = Repo.query!("SELECT DISTINCT status FROM #{prefix}.quality_gate_results").rows |> List.flatten()
    assert "block" in gates and "pass" in gates

    # Dates are relative to now: nothing in the future, the newest review is recent, the oldest about 90 days back.
    [[newest, oldest]] = Repo.query!("SELECT max(apple_created_at), min(apple_created_at) FROM #{prefix}.reviews").rows
    assert NaiveDateTime.diff(NaiveDateTime.utc_now(), newest) < 86_400
    assert NaiveDateTime.diff(NaiveDateTime.utc_now(), oldest) > 80 * 86_400

    unread = Repo.query!("SELECT count(*) FROM #{prefix}.notifications WHERE read_at IS NULL").rows |> hd() |> hd()
    assert unread > 0

    # Nothing was sent: no SMTP, no OpenAI, no webhook deliveries, placeholder connections stay disabled.
    assert Repo.query!("SELECT count(*) FROM #{prefix}.openai_settings").rows == [[0]]
    assert Repo.query!("SELECT count(*) FROM #{prefix}.webhook_deliveries").rows == [[0]]
    assert Repo.query!("SELECT bool_or(enabled) FROM #{prefix}.app_store_connections").rows == [[false]]
  end

  test "the demo admin signs in with the demo password and every main page renders", %{
    conn: conn,
    tenant: tenant
  } do
    conn = post(conn, "/api/auth/login", %{email: "admin@demo.test", password: DemoSeed.password()})
    assert redirected_to(conn, 303) == "/"
    conn = recycle(conn)

    [[review_id]] =
      Repo.query!("SELECT id FROM #{Tenancy.prefix(tenant.id)}.reviews WHERE status = 'awaiting_approval' LIMIT 1").rows

    [[incident_id]] =
      Repo.query!("SELECT id FROM #{Tenancy.prefix(tenant.id)}.incidents WHERE known_issue_id IS NOT NULL LIMIT 1").rows

    [[draft_id]] =
      Repo.query!(
        "SELECT id FROM #{Tenancy.prefix(tenant.id)}.review_drafts WHERE review_id = $1 LIMIT 1",
        [review_id]
      ).rows

    review_pages =
      for suffix <- [
            "",
            "/quality-gate?draftId=#{draft_id}",
            "/similar",
            "/journey",
            "/tools",
            "/operations",
            "/handoff"
          ],
          do: "/reviews/#{review_id}#{suffix}"

    for path <- @admin_pages ++ review_pages ++ ["/intelligence/incidents/#{incident_id}"] do
      path = follow_redirects(conn, path)
      html = conn |> get(path) |> html_response(200)
      refute html =~ "Internal Server Error", path
      assert {:ok, _view, _html} = live(conn, path), path
    end

    # The main pages show the seeded data.
    assert conn |> get("/reviews") |> html_response(200) =~ "Pulse Fitness"
    assert conn |> get("/intelligence") |> html_response(200) =~ "Apple-Watch"
  end

  # Some pages are aliases that redirect (e.g. /intelligence/advanced → /intelligence?tab=signals).
  defp follow_redirects(conn, path, hops \\ 3) do
    response = get(conn, path)

    if response.status in [301, 302, 303, 307, 308] and hops > 0,
      do: follow_redirects(conn, redirected_to(response, response.status), hops - 1),
      else: path
  end

  test "editor, viewer and server admin demo accounts can sign in", %{conn: conn} do
    for email <- ["editor@demo.test", "viewer@demo.test"] do
      response = post(build_conn(), "/api/auth/login", %{email: email, password: DemoSeed.password()})
      assert redirected_to(response, 303) == "/"
      signed_in = recycle(response)

      for path <- ["/", "/reviews", "/intelligence", "/notifications"],
          do: assert(signed_in |> get(path) |> html_response(200) =~ "Pulse Fitness", "#{email} #{path}")

      # The viewer only sees Pulse Fitness and Kochbuch Pro.
      if email == "viewer@demo.test",
        do: refute(signed_in |> get("/reviews") |> html_response(200) =~ "Haushaltsbuch Plus")
    end

    response =
      post(conn, "/api/auth/server/login", %{email: "server-admin@demo.test", password: DemoSeed.password()})

    assert redirected_to(response, 303) =~ "/server"
    server = recycle(response)
    assert server |> get("/server/tenants") |> html_response(200) =~ "Demo Workspace"

    for path <- ["/runtime", "/server/security"],
        do: assert({:ok, _view, _html} = live(server, path))
  end

  test "force replaces an existing demo tenant, without force it refuses", %{tenant: tenant} do
    assert_raise RuntimeError, ~r/demo tenant exists/, fn -> DemoSeed.run() end
    %{tenant: replaced} = DemoSeed.run(force: true)
    refute replaced.id == tenant.id
    assert {:ok, nil} = ReviewRelay.Tenants.get(tenant.id)
  end
end
