defmodule MetriOwl.Intelligence.CommandsTest do
  @moduledoc """
  The role checks of the intelligence actions live in the domain (`MetriOwl.Intelligence.Commands`), so the web forms
  and the public API are protected the same way: admin-only actions refuse editors and viewers, feedback work needs
  an editor with access to the feedback's app.
  """
  use MetriOwl.DataCase, async: false

  import Ecto.Query
  import MetriOwl.IntelligenceFixtures

  alias MetriOwl.Insights.AnalystActions
  alias MetriOwl.Intelligence.{Commands, FeedbackHub}

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant, name: "Alpha")
    other = app_fixture(tenant, name: "Beta")

    %{
      tenant: tenant,
      app: app,
      other: other,
      admin: admin_actor(tenant),
      editor: actor(tenant, restricted_user(tenant, [app.id])),
      viewer: actor(tenant, user_fixture(tenant, role: "viewer"))
    }
  end

  defp source(tenant, app) do
    {:ok, id} = FeedbackHub.save_feedback_source(tenant.id, %{name: "Support", kind: "support", app_id: app.id}, "test")
    id
  end

  test "admin-only actions refuse editors and viewers", ctx do
    incident = incident_fixture(ctx.tenant, ctx.app)
    issue = known_issue_fixture(ctx.tenant, ctx.app)

    refused = [
      &Commands.create_known_issue(&1, %{app_id: ctx.app.id, title: "x"}),
      &Commands.update_known_issue(&1, issue.id, %{title: "y"}),
      &Commands.set_incident_status(&1, incident.id, "resolved"),
      &Commands.promote_incident(&1, incident.id),
      &Commands.create_github_issue(&1, :incident, incident.id),
      &Commands.run_analyses/1,
      &Commands.save_watchlist(&1, %{app_id: ctx.app.id, topic: "t", keywords: ["k"]}),
      &Commands.start_outage(&1, %{app_id: ctx.app.id, title: "down"}),
      &Commands.record_decision(&1, %{entity_type: "incident", entity_id: incident.id, decision: "planned"}),
      &Commands.save_guardrails(&1, %{app_id: ctx.app.id}),
      &Commands.generate_evidence_pack(&1, "incident", incident.id),
      &Commands.save_competitor(&1, %{name: "Rival", apple_id: "1"}),
      &Commands.poll_all_competitors/1,
      &Commands.save_feedback_source(&1, %{name: "S", kind: "support"}),
      &Commands.poll_all_feedback_sources/1,
      &Commands.save_triage_rule(&1, %{name: "R"}),
      &Commands.create_followup(&1, issue.id),
      &Commands.detect_anomalies/1,
      &Commands.evaluate_gates/1,
      &Commands.sync_service_status/1,
      &Commands.save_approval_rule(&1, %{name: "P"})
    ]

    for actor <- [ctx.editor, ctx.viewer], fun <- refused do
      assert fun.(actor) == {:error, :forbidden}
    end

    assert sql_one(ctx.tenant, from(i in "incidents", where: i.id == ^incident.id, select: i.status)) == "open"
    assert {:ok, _id} = Commands.create_known_issue(ctx.admin, %{app_id: ctx.app.id, title: "Admin issue"})
    assert :ok = Commands.set_incident_status(ctx.admin, incident.id, "resolved")
  end

  test "feedback work: editors with access to the app, viewers never", ctx do
    own = source(ctx.tenant, ctx.app)
    foreign = source(ctx.tenant, ctx.other)

    assert {:ok, id} = Commands.add_feedback(ctx.editor, %{source_id: own, body: "Nice"})
    assert Commands.add_feedback(ctx.editor, %{source_id: foreign, body: "x"}) == {:error, :forbidden}
    assert Commands.add_feedback(ctx.viewer, %{source_id: own, body: "x"}) == {:error, :forbidden}
    # The admin-only form of the automation page refuses editors.
    assert Commands.add_feedback(ctx.editor, %{source_id: own, body: "x"}, :admin) == {:error, :forbidden}

    assert :ok = Commands.set_feedback_status(ctx.editor, id, "triaged")
    assert Commands.set_feedback_status(ctx.viewer, id, "ignored") == {:error, :forbidden}
    assert {:ok, _} = Commands.decide_feedback(ctx.editor, id, "planned", nil)

    {:ok, foreign_id} = FeedbackHub.add_manual_feedback(ctx.tenant.id, %{source_id: foreign, body: "B"}, "test")
    assert Commands.set_feedback_status(ctx.editor, foreign_id, "ignored") == {:error, :forbidden}
    assert Commands.decide_feedback(ctx.editor, foreign_id, "planned", nil) == {:error, :forbidden}

    assert sql_one(ctx.tenant, from(f in "feedback_items", where: f.id == ^foreign_id, select: f.status)) == "new"
    assert sql_one(ctx.tenant, from(f in "feedback_items", where: f.id == ^id, select: f.status)) == "triaged"
  end

  test "insights recalculation is admin-only in the domain", ctx do
    assert AnalystActions.run_insights(ctx.editor) == {:error, :forbidden}
    assert AnalystActions.run_insights(ctx.viewer) == {:error, :forbidden}
    assert {:ok, %{}} = AnalystActions.run_insights(ctx.admin)
  end
end
