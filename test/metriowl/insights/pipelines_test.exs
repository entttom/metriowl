defmodule MetriOwl.Insights.PipelinesTest do
  @moduledoc "Heuristics and write-once behaviour of the 10-minute and hourly intelligence passes."
  use MetriOwl.DataCase, async: false

  import MetriOwl.InsightsFixtures

  alias MetriOwl.Insights.{Advanced, Governance, InsightEngine, KnowledgeGraph, Predictive, Processing}

  setup do
    tenant = TestTenants.a()
    app!(tenant, "pl-app", "Pipeline App")
    label!(tenant, "pl-label", "Crash", "pl-crash")
    %{tenant: tenant}
  end

  defp incident!(tenant, id, review_ids, attrs \\ %{}) do
    attrs = Map.new(attrs)
    now = NaiveDateTime.utc_now()

    sql!(
      tenant,
      "INSERT INTO incidents (id,app_id,incident_key,title,summary,status,severity,app_version,label_id,review_count,created_at,updated_at) VALUES ($1,'pl-app',$1,$2,$3,$4,'warning',$5,$6,$7,$8,$8)",
      [
        id,
        Map.get(attrs, :title, "Crash bei Start"),
        Map.get(attrs, :summary),
        Map.get(attrs, :status, "open"),
        Map.get(attrs, :app_version, "2.0"),
        Map.get(attrs, :label_id, "pl-label"),
        length(review_ids),
        Map.get(attrs, :created_at, now)
      ]
    )

    for review_id <- review_ids do
      sql!(tenant, "INSERT INTO incident_reviews (id,incident_id,review_id,created_at) VALUES ($1,$2,$3,$4)", [
        Ash.UUID.generate(),
        id,
        review_id,
        now
      ])
    end
  end

  test "review insights: severity, churn, billing, expectation gaps, metadata claims, outage escalation", %{
    tenant: tenant
  } do
    now = NaiveDateTime.utc_now()

    sql!(
      tenant,
      "INSERT INTO app_metadata_expectations (app_id,store_claims,unsupported_capabilities,updated_at) VALUES ('pl-app','Offline Modus','offline',$1)",
      [now]
    )

    sql!(
      tenant,
      "INSERT INTO outage_modes (id,app_id,title,status,sla_hours,started_at) VALUES ('pl-out','pl-app','Ausfall','active',2,$1)",
      [now]
    )

    review!(tenant, "pl-app", "pl-churn",
      rating: 1,
      title: "Abo gekündigt",
      body: "Der Offline Modus fehlt, ich werde deinstallieren und mein Abo kündigen",
      reviewer_nickname: "Max"
    )

    review!(tenant, "pl-app", "pl-happy", rating: 5, body: "Super gut, danke!")

    assert %{processed: 2} = Advanced.enrich_review_insights(tenant.id, 100)
    churn = hd(sql!(tenant, "SELECT * FROM review_insights WHERE review_id='pl-churn'"))

    assert churn["churn_risk"] == 90
    assert churn["billing_sensitive"] == true
    assert Jason.decode!(churn["expectation_gap_json"]) == ["offline:unsupported"]
    assert Jason.decode!(churn["metadata_feedback_json"]) == ["claim:offline modus"]
    # 38 (1★) + round(90·0.35)=32 + billing 18 + expectation 8 + outage 20 = 116 → 100
    assert churn["severity_score"] == 100
    assert churn["reviewer_key"] == MetriOwl.Insights.Text.hash("pl-app|app_store|max")
    assert churn["resolution_reason"] == "no resolution evidence yet"

    triage = hd(sql!(tenant, "SELECT rule_id,priority,route FROM review_triage_state WHERE review_id='pl-churn'"))
    assert triage == %{"rule_id" => nil, "priority" => "urgent", "route" => "support"}
    assert value!(tenant, "SELECT sla_due_at IS NOT NULL FROM reviews WHERE id='pl-churn'")

    happy = hd(sql!(tenant, "SELECT * FROM review_insights WHERE review_id='pl-happy'"))
    # an active outage adds 20 to every review of the app
    assert happy["severity_score"] == 20
    assert happy["sentiment_score"] > 0
  end

  test "incident intelligence: hypothesis, confidence, actions, regression of a fixed known issue (audited)", %{
    tenant: tenant
  } do
    resolved = ago(30)

    sql!(
      tenant,
      "INSERT INTO known_issues (id,app_id,title,status,severity,resolved_at,created_at,updated_at) VALUES ('pl-old','pl-app','Alter Crash','fixed','critical',$1,$1,$1)",
      [resolved]
    )

    review!(tenant, "pl-app", "pl-x", rating: 1, body: "crash")
    incident!(tenant, "pl-old-inc", ["pl-x"], status: "resolved", created_at: ago(40))
    sql!(tenant, "UPDATE incidents SET known_issue_id='pl-old' WHERE id='pl-old-inc'")

    ids =
      for i <- 1..6 do
        review!(tenant, "pl-app", "pl-i#{i}",
          rating: 1,
          body: "Absturz beim Start nach Update",
          app_version: "2.0",
          at: ago(0.1)
        )
      end

    incident!(tenant, "pl-inc", ids)
    assert %{updated: 1} = Advanced.analyze_incidents(tenant.id)

    intel = hd(sql!(tenant, "SELECT * FROM incident_intelligence WHERE incident_id='pl-inc'"))
    assert intel["root_cause_hypothesis"] =~ "Betroffene Funktion: Crash."
    assert intel["root_cause_hypothesis"] =~ "Starke Häufung in Version 2.0 (100%)."
    assert intel["root_cause_hypothesis"] =~ "Häufige Begriffe: absturz (6)"
    assert intel["regression_of_known_issue_id"] == "pl-old"
    assert intel["confidence_score"] >= 60
    actions = Jason.decode!(intel["suggested_actions_json"])
    assert "Regression prüfen" in actions
    assert "Known Issue anlegen oder aktualisieren" in actions
    assert value!(tenant, "SELECT COUNT(*) FROM audit_logs WHERE event='incident.regression_detected'") == 1
  end

  test "watchlist and cross-app signals are raised once and updated in place", %{tenant: tenant} do
    app!(tenant, "pl-app2", "Second App")
    now = NaiveDateTime.utc_now()

    sql!(
      tenant,
      "INSERT INTO release_watchlists (id,app_id,topic,keywords_json,severity,active,created_at,updated_at) VALUES ('pl-w','pl-app','Login','[\"Login\"]','warning',true,$1,$1)",
      [now]
    )

    for {app, i} <- [{"pl-app", 1}, {"pl-app", 2}, {"pl-app2", 3}, {"pl-app2", 4}] do
      review!(tenant, app, "pl-c#{i}", rating: 2, body: "Login geht nicht", at: ago(1))
      assign_label!(tenant, "pl-c#{i}", "pl-label")
    end

    assert %{alerts: 1} = Advanced.evaluate_watchlists(tenant.id)
    assert %{alerts: 1} = Advanced.evaluate_watchlists(tenant.id)
    assert value!(tenant, "SELECT COUNT(*) FROM cross_app_signals WHERE signal_key LIKE 'watchlist:pl-w:%'") == 1

    assert %{signals: 1} = Advanced.detect_cross_app_patterns(tenant.id)
    assert %{signals: 1} = Advanced.detect_cross_app_patterns(tenant.id)
    signal = hd(sql!(tenant, "SELECT * FROM cross_app_signals WHERE signal_key='label:pl-label'"))
    assert signal["title"] == "App-übergreifendes Muster: Crash"
    assert signal["summary"] == "4 negative Reviews in 2 Apps innerhalb von 7 Tagen."
    assert signal["confidence_score"] == 81
  end

  test "release evidence, canaries and coverage", %{tenant: tenant} do
    for i <- 1..3, do: review!(tenant, "pl-app", "pl-v#{i}", rating: 1, app_version: "3.0", platform: "ios")
    assert %{updated: 1} = Advanced.build_release_evidence(tenant.id)
    evidence = Jason.decode!(value!(tenant, "SELECT evidence_json FROM release_evidence WHERE version='3.0'"))
    assert evidence["reviewCount"] == 3
    assert evidence["platform"] == "ios"

    [canary] = Advanced.release_canary_scores(tenant.id)
    assert canary.version == "3.0"
    assert canary.canary_score == 100
    assert canary.stage == 10

    assert [%{app_id: "pl-app", score: 100}] = Advanced.review_coverage_by_app(tenant.id)
    assert %{coverage: _, hot_phrases: _, duplicate_groups: _} = Advanced.dashboard(tenant.id)
  end

  test "predictive: v7 insights, questions, adaptive threshold, briefs and health", %{tenant: tenant} do
    review!(tenant, "pl-app", "pl-q",
      rating: 2,
      body: "Wie kann ich den Export auf dem iPad starten? Bitte helft",
      territory: "DE"
    )

    review!(tenant, "pl-app", "pl-n", rating: 4, body: "Nice app on my Pixel")

    assert %{processed: 2} = Predictive.enrich_v7_insights(tenant.id)
    q = hd(sql!(tenant, "SELECT * FROM review_v7_insights WHERE review_id='pl-q'"))
    assert q["question_detected"]
    assert q["question_text"] == "Wie kann ich den Export auf dem iPad starten?"
    assert q["inferred_platform"] == "Apple"
    assert q["funnel_stage"] == "export"
    assert Jason.decode!(q["devices_json"]) == ["iPad"]
    assert value!(tenant, "SELECT inferred_platform FROM review_v7_insights WHERE review_id='pl-n'") == "Android"

    assert [%{"id" => "pl-q"}] = Predictive.unanswered_question_queue(tenant.id, 10, ["pl-app"])
    assert [] = Predictive.unanswered_question_queue(tenant.id, 10, [])

    # 2 reviews in 7 days, half negative: e7 = 1 → ceil(1 + 2·√2) = 4
    assert %{threshold: 4, expected_negative7d: 1.0} = Predictive.adaptive_incident_threshold(tenant.id, "pl-app")

    assert %{updated: 1} = Predictive.calculate_app_health_scores(tenant.id)
    assert value!(tenant, "SELECT score FROM app_health_scores WHERE app_id='pl-app'") in 0..100

    assert %{created: 1} = Predictive.generate_executive_briefs(tenant.id)
    assert %{created: 0} = Predictive.generate_executive_briefs(tenant.id)
    body = Jason.decode!(value!(tenant, "SELECT body_json FROM executive_briefs WHERE app_id='pl-app'"))
    assert "1 priorisierte unbeantwortete Frage" in body["summary"]

    assert %{created: 1} = Predictive.generate_board_packs(tenant.id)
    assert %{created: 0} = Predictive.generate_board_packs(tenant.id)
    assert value!(tenant, "SELECT title FROM board_packs WHERE app_id='pl-app'") =~ "Pipeline App · Board Pack "

    # brief delivery happens once per brief (audit marker); board packs are not announced (no page shows them)
    assert %{delivered: 1, recipients: _} = Governance.deliver_executive_briefs(tenant.id)
    assert %{delivered: 0, recipients: 0} = Governance.deliver_executive_briefs(tenant.id)
    refute Map.has_key?(Governance.run(tenant.id), :board_delivery)
    assert sql!(tenant, "SELECT 1 FROM notifications WHERE title LIKE '%Board Pack%'", []) == []

    assert value!(tenant, "SELECT COUNT(*) FROM audit_logs WHERE event='executive_brief.delivered'") == 1
    assert value!(tenant, "SELECT COUNT(*) FROM audit_logs WHERE event='board_pack.delivered'") == 0
  end

  test "executive briefs: one combined notification per user, quiet apps left out", %{tenant: tenant} do
    app!(tenant, "pl-b", "Beta App")
    app!(tenant, "pl-quiet", "Quiet App")
    admin = MetriOwl.Fixtures.user_fixture(tenant, role: "admin")
    limited = MetriOwl.Fixtures.user_fixture(tenant, role: "editor", access_all_apps: false)
    nobody = MetriOwl.Fixtures.user_fixture(tenant, role: "editor", access_all_apps: false)
    now = NaiveDateTime.utc_now()

    for {user, app_id} <- [{limited, "pl-b"}, {nobody, "pl-quiet"}] do
      sql!(tenant, "INSERT INTO user_app_access (user_id,app_id,created_at) VALUES ($1,$2,$3)", [user.id, app_id, now])
    end

    for {app_id, summary} <- [
          {"pl-app", ["Product Health 55/100", "2 priorisierte unbeantwortete Fragen"]},
          {"pl-b", ["Mindestens ein Release mit erhöhtem Risiko"]},
          {"pl-quiet", []}
        ] do
      sql!(
        tenant,
        "INSERT INTO executive_briefs (id,app_id,brief_date,body_json,created_at) VALUES ($1,$2,$3,$4,$5)",
        ["brief-" <> app_id, app_id, Date.to_iso8601(Date.utc_today()), Jason.encode!(%{summary: summary}), now]
      )
    end

    assert %{delivered: 2, recipients: recipients} = Governance.deliver_executive_briefs(tenant.id)
    assert recipients >= 2
    assert %{delivered: 0, recipients: 0} = Governance.deliver_executive_briefs(tenant.id)

    rows =
      sql!(
        tenant,
        "SELECT user_id,app_id,body FROM notifications WHERE title='Daily Executive Brief' AND type='report' AND user_id=ANY($1)",
        [[admin.id, limited.id, nobody.id]]
      )

    by_user = Map.new(rows, &{&1["user_id"], &1})
    assert length(rows) == 2

    assert by_user[admin.id]["app_id"] == nil

    assert by_user[admin.id]["body"] ==
             "Beta App: Mindestens ein Release mit erhöhtem Risiko\nPipeline App: Product Health 55/100 · 2 priorisierte unbeantwortete Fragen"

    assert by_user[limited.id]["app_id"] == "pl-b"
    assert by_user[limited.id]["body"] == "Beta App: Mindestens ein Release mit erhöhtem Risiko"
    refute Map.has_key?(by_user, nobody.id)

    assert sql!(tenant, "SELECT entity_id FROM audit_logs WHERE event='executive_brief.delivered' ORDER BY 1") ==
             [%{"entity_id" => "brief-pl-app"}, %{"entity_id" => "brief-pl-b"}]
  end

  test "executive briefs: an unchanged brief is announced at most once a week", %{tenant: tenant} do
    MetriOwl.Fixtures.user_fixture(tenant, role: "admin")
    today = Date.utc_today()
    same = %{summary: ["1 priorisierte unbeantwortete Frage"], unansweredQuestions: [%{id: "r-1"}]}

    brief = fn id, day, body ->
      sql!(
        tenant,
        "INSERT INTO executive_briefs (id,app_id,brief_date,body_json,created_at) VALUES ($1,'pl-app',$2,$3,$4)",
        [id, Date.to_iso8601(day), Jason.encode!(body), NaiveDateTime.utc_now()]
      )
    end

    delivered = fn id ->
      MetriOwl.Audit.log(tenant.id, "executive_brief.delivered", entity_type: "executive_brief", entity_id: id)
    end

    # Delivered three days ago with the same content: today's brief stays quiet.
    brief.("brief-old", Date.add(today, -3), same)
    delivered.("brief-old")
    brief.("brief-today", today, same)
    assert %{delivered: 0} = Governance.deliver_executive_briefs(tenant.id)

    # A different question is news again.
    sql!(tenant, "UPDATE executive_briefs SET body_json=$1 WHERE id='brief-today'", [
      Jason.encode!(%{same | unansweredQuestions: [%{id: "r-2"}]})
    ])

    assert %{delivered: 1} = Governance.deliver_executive_briefs(tenant.id)
  end

  test "executive briefs: the same content is repeated after a week", %{tenant: tenant} do
    MetriOwl.Fixtures.user_fixture(tenant, role: "admin")
    today = Date.utc_today()
    body = Jason.encode!(%{summary: ["Product Health 55/100"]})

    for {id, day} <- [{"brief-week", Date.add(today, -7)}, {"brief-now", today}] do
      sql!(
        tenant,
        "INSERT INTO executive_briefs (id,app_id,brief_date,body_json,created_at) VALUES ($1,'pl-app',$2,$3,$4)",
        [id, Date.to_iso8601(day), body, NaiveDateTime.utc_now()]
      )
    end

    MetriOwl.Audit.log(tenant.id, "executive_brief.delivered", entity_type: "executive_brief", entity_id: "brief-week")
    assert %{delivered: 1} = Governance.deliver_executive_briefs(tenant.id)
  end

  test "executive briefs: English users get the summary lines in English", %{tenant: tenant} do
    german = MetriOwl.Fixtures.user_fixture(tenant, role: "admin")
    english = MetriOwl.Fixtures.user_fixture(tenant, role: "admin")
    MetriOwl.Notifications.UserLocale.remember(tenant.id, english.id, "en")

    sql!(
      tenant,
      "INSERT INTO executive_briefs (id,app_id,brief_date,body_json,created_at) VALUES ('brief-en','pl-app',$1,$2,$3)",
      [
        Date.to_iso8601(Date.utc_today()),
        Jason.encode!(%{
          summary: [
            "Hoher Issue Cost: Crash (70/100)",
            "Mindestens ein Release mit erhöhtem Risiko",
            "2 priorisierte unbeantwortete Fragen"
          ]
        }),
        NaiveDateTime.utc_now()
      ]
    )

    assert %{delivered: 1} = Governance.deliver_executive_briefs(tenant.id)

    body = fn user ->
      value!(tenant, "SELECT body FROM notifications WHERE title='Daily Executive Brief' AND user_id=$1", [user.id])
    end

    assert body.(english) ==
             "Pipeline App: High issue cost: Crash (70/100) · At least one release with elevated risk · 2 prioritized unanswered questions"

    assert body.(german) ==
             "Pipeline App: Hoher Issue Cost: Crash (70/100) · Mindestens ein Release mit erhöhtem Risiko · 2 priorisierte unbeantwortete Fragen"
  end

  test "draft intelligence uses the edit distance against the published reply", %{tenant: tenant} do
    review!(tenant, "pl-app", "pl-d", rating: 2, published_response_body: "Danke, wir prüfen das.")

    sql!(
      tenant,
      "INSERT INTO review_drafts (id,review_id,body,status,version_number,source,created_at,updated_at) VALUES ('pl-draft','pl-d','Danke, wir prüfen das!','submitted',1,'ai',$1,$1)",
      [NaiveDateTime.utc_now()]
    )

    assert Predictive.lev_ratio("kitten", "sitting") == 3 / 7
    assert Predictive.lev_ratio("", "") == 0
    assert Predictive.lev_ratio("a", "") == 1

    assert %{updated: 1} = Predictive.calculate_draft_intelligence(tenant.id)
    row = hd(sql!(tenant, "SELECT * FROM draft_intelligence WHERE draft_id='pl-draft'"))
    assert row["human_effort_score"] == 5
    assert_in_delta row["edit_distance_ratio"], 1 / 22, 0.0001
  end

  test "response audits: unsupported capability claims and contradictory official replies", %{tenant: tenant} do
    now = NaiveDateTime.utc_now()

    sql!(
      tenant,
      "INSERT INTO app_metadata_expectations (app_id,expected_capabilities,unsupported_capabilities,updated_at) VALUES ('pl-app','export','offline',$1)",
      [now]
    )

    review!(tenant, "pl-app", "pl-pos", rating: 3, published_response_body: "Offline is supported in the app.")
    review!(tenant, "pl-app", "pl-neg", rating: 3, published_response_body: "Offline is not supported, sorry.")

    assert %{checked: 2} = Predictive.audit_published_responses(tenant.id)
    assert value!(tenant, "SELECT contradiction_score FROM response_audits WHERE review_id='pl-pos'") == 80

    assert %{conflicts: 1} = Governance.detect_official_response_contradictions(tenant.id)
    issues = Jason.decode!(value!(tenant, "SELECT issues_json FROM response_audits WHERE review_id='pl-neg'"))
    assert "Offizielle Antworten enthalten widersprüchliche Aussagen zu „offline“ (1 positiv / 1 negativ)." in issues
    # the negative reply also mentions "supported", so the audit already scored it 80 (kept as the maximum)
    assert value!(tenant, "SELECT contradiction_score FROM response_audits WHERE review_id='pl-neg'") == 80

    assert [%{style: _, count: _} | _] = Governance.response_style_analysis(tenant.id, "pl-app")
  end

  test "pre-release risk for releases without reviews uses one row per NULL platform", %{tenant: tenant} do
    now = NaiveDateTime.utc_now()

    sql!(
      tenant,
      "INSERT INTO release_notes (id,app_id,source,version,notes,synced_at) VALUES ('pl-rn','pl-app','app_store','5.0','Major database migration',$1)",
      [now]
    )

    Governance.calculate_pre_release_risk(tenant.id)
    Governance.calculate_pre_release_risk(tenant.id)
    assert value!(tenant, "SELECT COUNT(*) FROM release_risk_scores WHERE version='5.0'") == 1
    components = Jason.decode!(value!(tenant, "SELECT components_json FROM release_risk_scores WHERE version='5.0'"))
    assert components["preRelease"] == true
    assert components["releaseNoteRiskTerms"] == 3
  end

  test "insight engine: fix verification, demand scores, management summary, retrospectives (write-once)", %{
    tenant: tenant
  } do
    resolved = ago(10)

    sql!(
      tenant,
      "INSERT INTO known_issues (id,app_id,title,status,severity,verification_status,recurrence_count,resolved_at,created_at,updated_at) VALUES ('pl-ki','pl-app','Crash','fixed','critical','monitoring',0,$1,$1,$1)",
      [resolved]
    )

    review!(tenant, "pl-app", "pl-seed", rating: 1, at: ago(20))
    incident!(tenant, "pl-ki-inc", ["pl-seed"], status: "resolved")
    sql!(tenant, "UPDATE incidents SET known_issue_id='pl-ki' WHERE id='pl-ki-inc'")

    for i <- 1..3 do
      review!(tenant, "pl-app", "pl-reg#{i}", rating: 2, app_version: "4.0", at: ago(8))
      assign_label!(tenant, "pl-reg#{i}", "pl-label")
    end

    sql!(
      tenant,
      "INSERT INTO feature_requests (id,app_id,request_key,title,status,review_count,demand_score,growth_score,unique_territories,unique_versions,created_at,updated_at) VALUES ('pl-fr','pl-app','k','Dark Mode','requested',1,0,0,0,0,$1,$1)",
      [NaiveDateTime.utc_now()]
    )

    sql!(
      tenant,
      "INSERT INTO feature_request_reviews (id,feature_request_id,review_id,created_at) VALUES ('pl-frr','pl-fr','pl-reg1',$1)",
      [
        NaiveDateTime.utc_now()
      ]
    )

    assert %{checked: 1, regressions: 1} = InsightEngine.verify_known_issue_fixes(tenant.id)
    issue = hd(sql!(tenant, "SELECT verification_status,recurrence_count FROM known_issues WHERE id='pl-ki'"))
    assert issue == %{"verification_status" => "regression", "recurrence_count" => 1}
    assert value!(tenant, "SELECT COUNT(*) FROM audit_logs WHERE event='known_issue.fix_regression_detected'") == 1

    assert %{updated: 1} = InsightEngine.recalculate_feature_demand_scores(tenant.id)
    assert value!(tenant, "SELECT demand_score FROM feature_requests WHERE id='pl-fr'") > 0

    assert %{created: 1} = InsightEngine.generate_management_summaries(tenant.id)
    assert %{created: 0} = InsightEngine.generate_management_summaries(tenant.id)

    assert %{created: 1} = InsightEngine.generate_release_postmortems(tenant.id)
    assert %{created: 0} = InsightEngine.generate_release_postmortems(tenant.id)

    assert value!(tenant, "SELECT title FROM insight_reports WHERE type='release_postmortem'") ==
             "Pipeline App 4.0 · 7-Tage Release Review"

    InsightEngine.generate_weekly_voc_reports(tenant.id)
    assert %{created: 0} = InsightEngine.generate_weekly_voc_reports(tenant.id)

    {_user, viewer} = restricted_actor(tenant, [])
    assert Enum.all?(InsightEngine.list_reports(tenant.id, 100, viewer.app_ids), &is_nil(&1["app_id"]))
  end

  test "knowledge graph: facts, provenance register, expiry, traversal depth", %{tenant: tenant} do
    review!(tenant, "pl-app", "pl-g1", rating: 1, title: "Crash")
    incident!(tenant, "pl-g-inc", ["pl-g1"])
    KnowledgeGraph.sync(tenant.id)

    KnowledgeGraph.upsert_fact(tenant.id, %{
      app_id: "pl-app",
      fact_key: "old",
      value: "Alt",
      source_type: "manual",
      source_id: "t",
      expires_at: NaiveDateTime.to_iso8601(ago(1))
    })

    context = KnowledgeGraph.provenance_context(tenant.id, "pl-app")
    assert context =~ "Fact provenance register."
    assert context =~ "[stale; confidence 50/100; source=manual:t] old: Alt; expires="

    graph = KnowledgeGraph.graph_for_entity(tenant.id, "incident", "pl-g-inc", 2)
    types = graph.nodes |> Enum.map(& &1.node_type) |> Enum.sort()
    assert types == ["app", "incident", "review"]
    assert Enum.any?(graph.edges, &(&1.relation == "evidence_for"))
  end

  test "Processing.run_tenant runs the due steps only", %{tenant: tenant} do
    review!(tenant, "pl-app", "pl-p1", rating: 1, body: "crash crash")
    assert {:ok, %{}} = Processing.run_tenant(tenant.id, %{})

    assert {:ok, %{advanced: %{reviews: %{processed: 1}}} = advanced} =
             Processing.run_tenant(tenant.id, %{advanced: true})

    refute Map.has_key?(advanced, :insights)

    assert {:ok, %{insights: %{graph: %{nodes: _}, predictive: %{health: _}}, governance: %{adaptive: _}}} =
             Processing.run_tenant(tenant.id, %{hourly: true})
  end
end
