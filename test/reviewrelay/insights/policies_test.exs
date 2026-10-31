defmodule ReviewRelay.Insights.PoliciesTest do
  @moduledoc "Ash policies of the Insights resources: tenant isolation (A vs. B), app access, admin-only writes."
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.InsightsFixtures

  alias ReviewRelay.Insights.{
    AppHealthScore,
    InsightReport,
    KnowledgeEdge,
    KnowledgeFact,
    KnowledgeNode,
    ReviewInsight,
    SimulationRun
  }

  alias ReviewRelay.Tenancy

  setup do
    a = TestTenants.a()
    b = TestTenants.b()
    now = NaiveDateTime.utc_now()

    for tenant <- [a, b] do
      app!(tenant, "po-1", "Visible")
      app!(tenant, "po-2", "Hidden")
      review!(tenant, "po-1", "po-r1")
      review!(tenant, "po-2", "po-r2")

      for {review_id, severity} <- [{"po-r1", 10}, {"po-r2", 90}] do
        sql!(
          tenant,
          "INSERT INTO review_insights (review_id,severity_score,detected_at,updated_at) VALUES ($1,$2,$3,$3)",
          [
            review_id,
            severity,
            now
          ]
        )
      end

      for app_id <- ["po-1", "po-2"] do
        sql!(tenant, "INSERT INTO app_health_scores (app_id,score,updated_at) VALUES ($1,50,$2)", [app_id, now])
      end

      sql!(
        tenant,
        "INSERT INTO insight_reports (id,app_id,type,report_key,title,body_json,created_at) VALUES ('rep-1','po-1','weekly_voc','k1','A','{}',$1),('rep-2','po-2','weekly_voc','k2','B','{}',$1),('rep-3',NULL,'team_quality','k3','T','{}',$1)",
        [now]
      )

      sql!(
        tenant,
        "INSERT INTO knowledge_facts (id,app_id,fact_key,value,source_type,created_at,updated_at) VALUES ('f-1','po-1','k','v','manual',$1,$1),('f-2','po-2','k','v','manual',$1,$1),('f-3',NULL,'k','v','manual',$1,$1)",
        [now]
      )

      sql!(
        tenant,
        "INSERT INTO knowledge_nodes (id,node_type,entity_id,app_id,label,updated_at) VALUES ('n-1','review','po-r1','po-1','r1',$1),('n-2','review','po-r2','po-2','r2',$1),('n-3','decision','d',NULL,'d',$1)",
        [now]
      )

      sql!(
        tenant,
        "INSERT INTO knowledge_edges (id,from_node_id,to_node_id,relation,created_at,updated_at) VALUES ('e-1','n-3','n-1','decision_for',$1,$1),('e-2','n-3','n-2','decision_for',$1,$1)",
        [now]
      )
    end

    {_user, viewer} = restricted_actor(a, ["po-1"])
    %{a: a, b: b, viewer: viewer, admin: admin_actor(a)}
  end

  # Reads that fail a policy are filtered to nothing (Ash default) or forbidden; both must leak no row.
  defp denied?({:ok, []}), do: true
  defp denied?({:error, %Ash.Error.Forbidden{}}), do: true
  defp denied?(_), do: false

  defp ids(resource, actor, tenant, key \\ :id) do
    resource
    |> Ash.read!(actor: actor, tenant: Tenancy.prefix(tenant.id))
    |> Enum.map(&Map.fetch!(&1, key))
    |> Enum.sort()
  end

  test "a restricted viewer only reads rows of accessible apps (direct and via review)", %{a: a, viewer: viewer} do
    assert ids(AppHealthScore, viewer, a, :app_id) == ["po-1"]
    assert ids(ReviewInsight, viewer, a, :review_id) == ["po-r1"]
    assert ids(InsightReport, viewer, a) == ["rep-1", "rep-3"]
    assert ids(KnowledgeFact, viewer, a) == ["f-1", "f-3"]
    assert ids(KnowledgeNode, viewer, a) == ["n-1", "n-3"]
    assert ids(KnowledgeEdge, viewer, a) == ["e-1"]
  end

  test "admins read every app; simulation runs are admin-only", %{a: a, admin: admin, viewer: viewer} do
    assert ids(ReviewInsight, admin, a, :review_id) == ["po-r1", "po-r2"]
    assert ids(KnowledgeEdge, admin, a) == ["e-1", "e-2"]

    ReviewRelay.Insights.ProductAnalyst.simulate_approval_policy(admin, %{app_id: "po-1"})
    assert length(Ash.read!(SimulationRun, Tenancy.opts(admin))) == 1
    assert denied?(Ash.read(SimulationRun, Tenancy.opts(viewer)))
  end

  test "cross-tenant: a user of A can never read or write B's insights", %{a: a, b: b, admin: admin, viewer: viewer} do
    for actor <- [admin, viewer], resource <- [ReviewInsight, AppHealthScore, KnowledgeFact, InsightReport] do
      assert denied?(Ash.read(resource, actor: actor, tenant: Tenancy.prefix(b.id)))
    end

    fact = KnowledgeFact |> Ash.Query.for_read(:read) |> Ash.read!(Tenancy.system_opts(b.id)) |> hd()

    assert {:error, %Ash.Error.Forbidden{}} =
             fact |> Ash.Changeset.for_update(:reject, %{}) |> Ash.update(actor: admin, tenant: Tenancy.prefix(b.id))

    assert value!(b, "SELECT COUNT(*) FROM knowledge_facts WHERE status='rejected'") == 0
    assert ids(ReviewInsight, admin, a, :review_id) == ["po-r1", "po-r2"]
  end

  test "writes are admin-only: viewers cannot reject facts or create reports", %{a: a, viewer: viewer, admin: admin} do
    fact =
      KnowledgeFact |> Ash.Query.for_read(:read) |> Ash.read!(Tenancy.system_opts(a.id)) |> Enum.find(&(&1.id == "f-1"))

    assert {:error, %Ash.Error.Forbidden{}} =
             fact |> Ash.Changeset.for_update(:reject, %{}) |> Ash.update(Tenancy.opts(viewer))

    assert {:error, %Ash.Error.Forbidden{}} =
             InsightReport
             |> Ash.Changeset.for_create(:create, %{type: "weekly_voc", report_key: "x", title: "x", body_json: "{}"})
             |> Ash.create(Tenancy.opts(viewer))

    assert {:ok, %{status: "rejected"}} =
             fact |> Ash.Changeset.for_update(:reject, %{}) |> Ash.update(Tenancy.opts(admin))
  end

  test "server administrators and actors without a tenant see nothing", %{a: a} do
    server = %ReviewRelay.Actor{kind: :server_admin, server_admin_id: "srv"}
    assert denied?(Ash.read(ReviewInsight, actor: server, tenant: Tenancy.prefix(a.id)))
    assert denied?(Ash.read(ReviewInsight, actor: nil, tenant: Tenancy.prefix(a.id)))
  end
end
