defmodule ReviewRelay.Insights.RegressionTest do
  @moduledoc "Insights cases of src/scripts/review-regression-test.ts, ported 1:1 (test names quote the TS case)."
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.InsightsFixtures

  alias ReviewRelay.Insights.{Advanced, Analyst, Governance, InsightEngine, KnowledgeGraph, Predictive}

  setup do
    tenant = TestTenants.a()
    app!(tenant, "bi-app", "Intel App")
    label!(tenant, "bi-label", "Sync", "bi-sync")
    %{tenant: tenant}
  end

  defp seed_intelligence(tenant) do
    for i <- 0..3 do
      review!(tenant, "bi-app", "bi-r#{i}",
        rating: 1,
        body: "Synchronisation stürzt ständig ab",
        app_version: "9.0",
        at: ago(1)
      )

      assign_label!(tenant, "bi-r#{i}", "bi-label")
    end

    for i <- 0..9 do
      review!(tenant, "bi-app", "bi-s#{i}",
        rating: 1,
        body: "Identical campaign text for abuse detection",
        app_version: "9.0",
        at: ago(0.1)
      )
    end
  end

  test "intelligence: same-day phrase-trend rerun does not abort the worker · NFC tokens keep 'stürzt'", %{
    tenant: tenant
  } do
    seed_intelligence(tenant)
    assert %{phrases: %{updated: _}} = Advanced.run(tenant.id)
    assert %{phrases: %{updated: _}} = Advanced.run(tenant.id)

    assert value!(tenant, "SELECT 1 FROM phrase_trends WHERE app_id='bi-app' AND phrase='stürzt'") == 1
  end

  test "intelligence: NULL-platform release risk is not duplicated on re-run", %{tenant: tenant} do
    seed_intelligence(tenant)
    Predictive.calculate_release_risk_scores(tenant.id)
    Predictive.calculate_release_risk_scores(tenant.id)

    assert value!(tenant, "SELECT COUNT(*) FROM release_risk_scores WHERE app_id='bi-app' AND version='9.0'") == 1
    assert value!(tenant, "SELECT platform FROM release_risk_scores WHERE app_id='bi-app' AND version='9.0'") == nil
  end

  test "intelligence: workspace-wide team quality report is not duplicated on re-run", %{tenant: tenant} do
    InsightEngine.generate_team_quality_reports(tenant.id)
    InsightEngine.generate_team_quality_reports(tenant.id)

    assert value!(tenant, "SELECT COUNT(*) FROM insight_reports WHERE type='team_quality'") == 1
    assert value!(tenant, "SELECT app_id FROM insight_reports WHERE type='team_quality'") == nil
  end

  test "intelligence: rejected knowledge fact is not revived by the hourly graph sync", %{tenant: tenant} do
    now = NaiveDateTime.utc_now()

    sql!(
      tenant,
      "INSERT INTO known_issues (id,app_id,title,status,severity,created_at,updated_at) VALUES ('bi-ki','bi-app','Crash','investigating','warning',$1,$1)",
      [now]
    )

    KnowledgeGraph.sync(tenant.id)
    fact_id = value!(tenant, "SELECT id FROM knowledge_facts WHERE fact_key='known_issue:bi-ki'")
    KnowledgeGraph.reject_fact(tenant.id, fact_id)
    KnowledgeGraph.sync(tenant.id)

    assert value!(tenant, "SELECT status FROM knowledge_facts WHERE id=$1", [fact_id]) == "rejected"
  end

  test "governance: manual incident status beats the adaptive threshold", %{tenant: tenant} do
    at = NaiveDateTime.utc_now()

    sql!(
      tenant,
      "INSERT INTO incidents (id,app_id,incident_key,title,status,severity,review_count,created_at,updated_at) VALUES ('gov-inc','bi-app','gov-key','Gov','open','warning',50,$1,$1)",
      [at]
    )

    ReviewRelay.Audit.log(tenant.id, "incident.detected",
      entity_type: "incident",
      entity_id: "gov-inc",
      actor: "worker"
    )

    # setIncidentStatus("gov-inc","monitoring","web:regression",…)
    sql!(tenant, "UPDATE incidents SET status='monitoring' WHERE id='gov-inc'")

    ReviewRelay.Audit.log(tenant.id, "incident.status_changed",
      entity_type: "incident",
      entity_id: "gov-inc",
      actor: "web:regression",
      detail: %{status: "monitoring"}
    )

    Governance.apply_adaptive_incident_governance(tenant.id)
    assert value!(tenant, "SELECT status FROM incidents WHERE id='gov-inc'") == "monitoring"
  end

  test "governance: adaptive threshold opens/monitors detected incidents and rate-limits automatic flips", %{
    tenant: tenant
  } do
    at = NaiveDateTime.utc_now()

    sql!(
      tenant,
      "INSERT INTO incidents (id,app_id,incident_key,title,status,severity,review_count,created_at,updated_at) VALUES ('auto-inc','bi-app','auto-key','Auto','open','warning',1,$1,$1)",
      [at]
    )

    sql!(
      tenant,
      "INSERT INTO incident_intelligence (incident_id,suggested_actions_json,updated_at) VALUES ('auto-inc','[\"Adaptiver Schwellenwert: 9 Reviews in 7 Tagen\",\"Engineering prüfen\"]',$1)",
      [at]
    )

    ReviewRelay.Audit.log(tenant.id, "incident.detected",
      entity_type: "incident",
      entity_id: "auto-inc",
      actor: "worker"
    )

    assert %{changed: 1} = Governance.apply_adaptive_incident_governance(tenant.id)
    assert value!(tenant, "SELECT status FROM incidents WHERE id='auto-inc'") == "monitoring"

    actions =
      Jason.decode!(
        value!(tenant, "SELECT suggested_actions_json FROM incident_intelligence WHERE incident_id='auto-inc'")
      )

    assert actions == ["Engineering prüfen", "Adaptiver Schwellenwert: 3 Reviews in 7 Tagen"]

    sql!(tenant, "UPDATE incidents SET review_count=10 WHERE id='auto-inc'")
    assert %{changed: 0} = Governance.apply_adaptive_incident_governance(tenant.id)
    assert value!(tenant, "SELECT status FROM incidents WHERE id='auto-inc'") == "monitoring"
  end

  test "intel text: stopword-free hot phrases · readable known-issue facts · localised summaries/actions", %{
    tenant: tenant
  } do
    for i <- 0..2 do
      review!(tenant, "bi-app", "txt-#{i}",
        rating: 2,
        body: "Nach dem Update stürzt die App nach dem Start ab",
        at: ago(1)
      )
    end

    Advanced.run(tenant.id)

    assert value!(tenant, "SELECT 1 FROM phrase_trends WHERE app_id='bi-app' AND phrase IN ('nach','dem','die')") == nil
    assert value!(tenant, "SELECT 1 FROM phrase_trends WHERE app_id='bi-app' AND phrase='update'") == 1

    now = NaiveDateTime.utc_now()

    sql!(
      tenant,
      "INSERT INTO known_issues (id,app_id,title,status,severity,created_at,updated_at) VALUES ('bi-ki','bi-app','Crash','investigating','warning',$1,$1)",
      [now]
    )

    KnowledgeGraph.sync(tenant.id)
    sql!(tenant, "UPDATE known_issues SET status='fixed',fixed_version='9.1',updated_at=$1 WHERE id='bi-ki'", [now])
    KnowledgeGraph.sync(tenant.id)

    fact = value!(tenant, "SELECT value FROM knowledge_facts WHERE fact_key='known_issue:bi-ki'")
    assert fact == "Known Issue „Crash“: behoben in Version 9.1."
    assert ReviewRelayWeb.IntelI18n.text(fact, "en") == "Known issue “Crash”: fixed in version 9.1."

    assert ReviewRelayWeb.IntelI18n.text(
             "6 negative Reviews in den letzten 7 Tagen · Ø 1,33 Sterne · Version 4.0.0.",
             "en"
           ) ==
             "6 negative reviews in the last 7 days · avg 1.33 stars · version 4.0.0."

    assert ReviewRelayWeb.IntelI18n.text("Adaptiver Schwellenwert: 6 Reviews in 7 Tagen", "en") ==
             "Adaptive threshold: 6 reviews in 7 days"

    assert ReviewRelayWeb.IntelI18n.text("App-übergreifendes Muster: Sync", "en") == "Cross-app pattern: Sync"
    assert ReviewRelayWeb.IntelI18n.text("App-übergreifendes Muster: Sync", "de") == "App-übergreifendes Muster: Sync"
  end

  test "perf guard: incremental knowledge graph (watermark + back-fill of missing review nodes)", %{tenant: tenant} do
    app!(tenant, "kg-app", "KG App")
    now = NaiveDateTime.utc_now()
    review!(tenant, "kg-app", "kg-1", title: "First", at: now)
    review!(tenant, "kg-app", "kg-2", title: "Second", at: now)
    KnowledgeGraph.sync(tenant.id)

    label = fn id ->
      value!(tenant, "SELECT label FROM knowledge_nodes WHERE node_type='review' AND entity_id=$1", [id])
    end

    assert label.("kg-1") == "3★ First"
    assert label.("kg-2") == "3★ Second"

    sql!(tenant, "UPDATE reviews SET title='First edited',updated_at=$1 WHERE id='kg-1'", [
      NaiveDateTime.add(NaiveDateTime.utc_now(), 1, :second)
    ])

    review!(tenant, "kg-app", "kg-3", title: "Third", at: now)
    KnowledgeGraph.sync(tenant.id)

    assert label.("kg-1") == "3★ First edited"
    assert label.("kg-3") == "3★ Third"
  end

  test "perf guard: convergent insight staleness (advancedInsightCandidates)", %{tenant: tenant} do
    app!(tenant, "kg-app", "KG App")
    for id <- ["kg-1", "kg-2"], do: review!(tenant, "kg-app", id, title: id, at: ago(0.0007))
    old = ago(90)
    review!(tenant, "kg-app", "kg-old", rating: 2, title: "Old", status: "imported", at: old)

    Advanced.enrich_review_insights(tenant.id, 50)
    assert Advanced.insight_candidates(tenant.id, 50) == []

    sql!(tenant, "UPDATE review_insights SET updated_at=$1", [ago(2)])
    stale = Advanced.insight_candidates(tenant.id, 50)
    refute "kg-old" in stale
    assert "kg-1" in stale

    sql!(tenant, "UPDATE reviews SET title='Old edited',updated_at=$1 WHERE id='kg-old'", [NaiveDateTime.utc_now()])
    assert "kg-old" in Advanced.insight_candidates(tenant.id, 50)
  end

  test "public API/MCP app-access guards: app-less knowledge-graph roots do not leak neighbours of inaccessible apps",
       %{tenant: tenant} do
    app!(tenant, "app-a", "App A")
    app!(tenant, "app-b", "App B")
    review!(tenant, "app-a", "api-review-0", body: "body 0")
    review!(tenant, "app-b", "api-review-5", body: "body 5")
    now = NaiveDateTime.utc_now()

    for {id, type, entity, app} <- [
          {"kn-decision", "decision", "d1", nil},
          {"kn-review-a", "review", "api-review-0", "app-a"},
          {"kn-review-b", "review", "api-review-5", "app-b"}
        ] do
      sql!(
        tenant,
        "INSERT INTO knowledge_nodes (id,node_type,entity_id,app_id,label,updated_at) VALUES ($1,$2,$3,$4,$5,$6)",
        [
          id,
          type,
          entity,
          app,
          "#{type} #{entity}",
          now
        ]
      )
    end

    for to <- ["kn-review-a", "kn-review-b"] do
      sql!(
        tenant,
        "INSERT INTO knowledge_edges (id,from_node_id,to_node_id,relation,created_at,updated_at) VALUES ($1,'kn-decision',$2,'decision_for',$3,$3)",
        ["ke-#{to}", to, now]
      )
    end

    {_user, viewer} = restricted_actor(tenant, ["app-a"])
    assert {:ok, graph} = Analyst.graph(tenant.id, viewer, "decision", "d1")
    assert Enum.any?(graph.nodes, &(&1.id == "kn-review-a"))
    refute Enum.any?(graph.nodes, &(&1.app_id == "app-b"))
    assert Enum.all?(graph.edges, &(&1.to_node_id != "kn-review-b"))

    assert {:error, :forbidden} = Analyst.graph(tenant.id, viewer, "review", "api-review-5")
    assert {:error, :not_found} = Analyst.graph(tenant.id, viewer, "review", "missing")

    admin = admin_actor(tenant)
    assert {:ok, full} = Analyst.graph(tenant.id, admin, "decision", "d1")
    assert Enum.any?(full.nodes, &(&1.id == "kn-review-b"))
  end
end
