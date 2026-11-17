defmodule ReviewRelay.Intelligence.AutomationTest do
  # Triage rules, feature requests, follow-up campaigns, rating uplift, analytics, context and the processing pass.
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.IntelligenceFixtures

  alias ReviewRelay.Intelligence.{
    Analytics,
    Context,
    FeatureRequest,
    FeatureRequests,
    FollowupCampaign,
    Followups,
    Processing,
    RatingUplift,
    Triage,
    Util,
    VocManagement
  }

  defmodule FakeDrafts do
    @moduledoc false
    def generate(_tenant_id, review, opts) do
      if review.body == "fail",
        do: {:error, ReviewRelay.UserError.new("KI nicht erreichbar.", "AI unavailable.")},
        else: {:ok, %{body: "Danke! " <> opts[:instruction], model: "test"}}
    end
  end

  setup do
    tenant = TestTenants.a()
    %{tenant: tenant, app: app_fixture(tenant), opts: ReviewRelay.Tenancy.system_opts(tenant.id)}
  end

  defp feature_label(tenant) do
    tenant.id
    |> ReviewRelay.Tenancy.system_opts()
    |> then(&Ash.read!(ReviewRelay.AI.ReviewLabel, &1))
    |> Enum.find(&(&1.slug == "feature-request"))
  end

  describe "triage rules (applyTriageRules)" do
    test "save validates names, ratings and assignees; first matching rule applies once", %{tenant: tenant, app: app} do
      assert {:error, %{en: "Triage rule name is missing."}} = Triage.save_rule(tenant.id, %{name: " "}, "test")

      assert {:error, %{en: "The minimum rating must not be greater than the maximum rating."}} =
               Triage.save_rule(tenant.id, %{name: "x", min_rating: "4", max_rating: "2"}, "test")

      disabled = user_fixture(tenant, %{enabled: false})

      assert {:error, %{en: "The assignee is not active."}} =
               Triage.save_rule(tenant.id, %{name: "x", assign_user_id: disabled.id}, "test")

      other_app = app_fixture(tenant)
      restricted = restricted_user(tenant, [other_app.id])

      assert {:error, %{en: "The assignee has no access to this app."}} =
               Triage.save_rule(tenant.id, %{name: "x", app_id: app.id, assign_user_id: restricted.id}, "test")

      assignee = user_fixture(tenant)

      {:ok, rule_id} =
        Triage.save_rule(
          tenant.id,
          %{
            name: "Crashes",
            app_id: app.id,
            max_rating: "2",
            territory: "at",
            priority: "urgent",
            route: "development",
            assign_user_id: assignee.id,
            sla_hours: "8",
            priority_order: "5"
          },
          "test"
        )

      {:ok, _} = Triage.save_rule(tenant.id, %{name: "Catch all", priority_order: "50"}, "test")
      review = review_fixture(tenant, app, %{rating: 1, territory: "AT", status: "new"})
      review_fixture(tenant, app, %{rating: 5, status: "published"})

      assert %{evaluated: 1, applied: 1} = Triage.apply_rules(tenant.id)

      state =
        Util.one(
          tenant.id,
          from(s in "review_triage_state",
            where: s.review_id == ^review.id,
            select: %{rule: s.rule_id, p: s.priority, r: s.route}
          )
        )

      assert state == %{rule: rule_id, p: "urgent", r: "development"}

      stored =
        Util.one(
          tenant.id,
          from(r in "reviews", where: r.id == ^review.id, select: %{a: r.assigned_user_id, due: r.sla_due_at})
        )

      assert stored.a == assignee.id
      assert stored.due

      # Unchanged rule: not applied again.
      assert %{applied: 0} = Triage.apply_rules(tenant.id)
      assert Util.one(tenant.id, from(a in "triage_rule_applications", select: count())) == 1

      assert :ok = Triage.delete_rule(tenant.id, rule_id, "test")
      assert {:error, %{en: "Triage rule not found."}} = Triage.delete_rule(tenant.id, rule_id, "test")
    end
  end

  describe "feature requests (detectFeatureRequests)" do
    test "clusters similar wishes per app and links every review once", %{tenant: tenant, app: app, opts: opts} do
      label = feature_label(tenant)

      for body <- [
            "Bitte Dark Mode für die Einstellungen hinzufügen",
            "Dark Mode für Einstellungen wäre super",
            "Export als CSV Datei ermöglichen"
          ] do
        review = review_fixture(tenant, app, %{rating: 4, title: nil, body: body})
        assign_label(tenant, review, label)
      end

      assert %{created: 2, linked: 3} = FeatureRequests.detect(tenant.id)
      assert %{created: 0, linked: 0} = FeatureRequests.detect(tenant.id)

      requests = Ash.read!(FeatureRequest, opts) |> Enum.sort_by(& &1.review_count, :desc)
      assert [%{review_count: 2, status: "requested"}, %{review_count: 1}] = requests

      [top | _] = requests
      actor = admin_actor(tenant)
      :ok = FeatureRequests.update(tenant.id, top.id, %{status: "shipped", title: ""}, actor)
      assert %{status: "shipped", title: title, shipped_at: %DateTime{}} = Ash.get!(FeatureRequest, top.id, opts)
      assert title == top.title

      :ok =
        VocManagement.save_roadmap_link(
          tenant.id,
          %{feature_request_id: top.id, status: "planned", target_version: "3.0"},
          actor
        )

      assert %{roadmap_status: "planned", target_version: "3.0"} =
               Ash.get!(ReviewRelay.Intelligence.FeatureRoadmapLink, top.id, opts)
    end
  end

  describe "follow-up campaigns" do
    setup %{tenant: tenant, app: app} do
      put_contract(ReviewRelay.AI.Drafts, FakeDrafts)
      issue = known_issue_fixture(tenant, app, %{status: "investigating", fixed_version: "2.1"})
      incident = incident_fixture(tenant, app, %{known_issue_id: issue.id})

      reviews =
        for body <- ["ok", "fail", "no answer"] do
          review =
            review_fixture(tenant, app, %{body: body, published_response_body: if(body != "no answer", do: "Antwort")})

          Util.insert_ignore(tenant.id, "incident_reviews", [
            %{id: Util.uuid(), incident_id: incident.id, review_id: review.id, created_at: DateTime.utc_now()}
          ])

          review
        end

      %{issue: issue, reviews: reviews}
    end

    test "only for fixed issues, one active campaign, drafts via the AI contract", %{
      tenant: tenant,
      issue: issue,
      opts: opts,
      reviews: [ok | _]
    } do
      actor = admin_actor(tenant)

      assert {:error, %{en: "Follow-up campaigns are only possible once the known issue is marked as fixed."}} =
               Followups.create_campaign(tenant.id, issue.id, actor)

      :ok =
        ReviewRelay.Intelligence.ProductIntelligence.update_known_issue(tenant.id, issue.id, %{status: "fixed"}, actor)

      {:ok, campaign_id} = Followups.create_campaign(tenant.id, issue.id, actor)

      assert {:error, %{en: "An active follow-up campaign already exists for this known issue."}} =
               Followups.create_campaign(tenant.id, issue.id, actor)

      assert %{drafted: 1, failed: 1} = Followups.process(tenant.id, 5)

      assert %{status: "partial", total_count: 2, draft_count: 1, failed_count: 1} =
               Ash.get!(FollowupCampaign, campaign_id, opts)

      [draft] = Ash.read!(ReviewRelay.Reviews.ReviewDraft, opts)
      assert draft.review_id == ok.id
      assert draft.source == "ai_followup"
      assert draft.human_instruction == "followup:#{issue.id}"
      assert draft.body =~ "Confirmed fixed version: 2.1."
      assert Util.one(tenant.id, from(r in "reviews", where: r.id == ^ok.id, select: r.status)) == "draft_ready"
    end

    test "the worker keeps follow-ups pending while the tenant has no AI access", %{
      tenant: tenant,
      issue: issue,
      opts: opts
    } do
      actor = admin_actor(tenant)

      :ok =
        ReviewRelay.Intelligence.ProductIntelligence.update_known_issue(tenant.id, issue.id, %{status: "fixed"}, actor)

      {:ok, campaign_id} = Followups.create_campaign(tenant.id, issue.id, actor)
      refute ReviewRelay.AI.OpenAI.configured?(tenant.id)

      assert {:ok, %{followups: %{drafted: 0, failed: 0}}} = Processing.run_base(tenant.id)

      # Nothing failed for good (a failed campaign would block a new one for this known issue).
      assert %{status: "pending", failed_count: 0} = Ash.get!(FollowupCampaign, campaign_id, opts)

      assert sql_all(tenant, from(x in "followup_campaign_reviews", select: x.status)) == ["pending", "pending"]

      ReviewRelay.Fixtures.AI.configure_openai(tenant)
      assert {:ok, %{followups: %{drafted: 1, failed: 1}}} = Processing.run_base(tenant.id)
    end
  end

  test "rating uplift counts rating changes after the first publication by source", %{tenant: tenant, app: app} do
    review = review_fixture(tenant, app, %{rating: 4, published_response_body: "Danke"})
    published_at = DateTime.add(DateTime.utc_now(), -3600, :second)

    ReviewRelay.Audit.log(tenant.id, "review.web_published", entity_type: "review", entity_id: review.id, actor: "test")
    Util.update_all(tenant.id, from(l in "audit_logs", where: l.entity_id == ^review.id), created_at: published_at)

    create!(tenant, ReviewRelay.Reviews.ReviewRevision, %{
      review_id: review.id,
      previous_rating: 1,
      new_rating: 4,
      changed_fields: ~s(["rating"]),
      detected_at: DateTime.utc_now()
    })

    create!(tenant, ReviewRelay.Reviews.ReviewDraft, %{
      review_id: review.id,
      body: "Danke",
      status: "submitted",
      source: "ai_web"
    })

    uplift = RatingUplift.compute(tenant.id)
    assert %{changed_after_response: 1, improved: 1, answered_negative: 1} = uplift
    assert uplift.average_delta == 3.0
    assert Enum.find(uplift.by_source, &(&1.source == "ai")).improved == 1
  end

  test "detect_trends finds rating drops and label spikes (7 vs 28 days)", %{tenant: tenant, app: app} do
    label = label_fixture(tenant, %{name: "Login"})

    for _ <- 1..4, do: review_fixture(tenant, app, %{rating: 5, apple_created_at: days_ago(20)})

    for _ <- 1..4 do
      review = review_fixture(tenant, app, %{rating: 1, apple_created_at: days_ago(2)})
      assign_label(tenant, review, label)
    end

    trends = Analytics.detect_trends(tenant.id)
    drop = Enum.find(trends, &(&1.kind == "rating_drop"))
    assert drop.severity == "critical"
    assert drop.detail == "Ø 1,00 Sterne in den letzten 7 Tagen gegenüber Ø 5,00 in den 28 Tagen davor."
    spike = Enum.find(trends, &(&1.kind == "label_spike"))
    assert spike.title == "Login nimmt bei #{app.name} zu"
    assert spike.key == "label-spike:#{app.id}:#{label.id}"

    [en | _] = Analytics.detect_trends(tenant.id, locale: "en", app_id: app.id)
    assert en.title =~ "Rating trend for" or en.title =~ "is increasing for"
  end

  test "similar reviews rank by text, labels and app", %{tenant: tenant, app: app} do
    target = review_fixture(tenant, app, %{title: nil, body: "Synchronisation stürzt beim Start ständig ab"})
    similar = review_fixture(tenant, app, %{title: nil, body: "Die Synchronisation stürzt ständig ab"})
    review_fixture(tenant, app, %{title: nil, rating: 5, body: "Tolle App, gerne wieder"})

    assert [%{review: %{id: id}, score: score}] = Analytics.similar_reviews(tenant.id, target.id, 10)
    assert id == similar.id
    assert score >= 0.16
    assert Analytics.similar_reviews(tenant.id, target.id, 10, ["other-app"]) == []
  end

  test "analytics page data aggregates per app and window", %{tenant: tenant, app: app} do
    review_fixture(tenant, app, %{rating: 1, apple_created_at: days_ago(1), territory: "AT", app_version: "1.0"})
    review_fixture(tenant, app, %{rating: 5, apple_created_at: days_ago(40), status: "published", territory: nil})
    now = System.system_time(:millisecond)
    buckets = [%{from: now - 14 * 86_400_000, to: now - 7 * 86_400_000}, %{from: now - 7 * 86_400_000, to: now}]

    data = Analytics.page_data(tenant.id, nil, 30, buckets)
    assert data.metrics.total == 2
    assert data.metrics.last7 == 1
    assert data.metrics.response_rate == 0.5
    assert data.cur.total == 1
    assert data.cur.low == 1
    assert [%{count: 0}, %{count: 1, neg: 1}] = data.buckets
    assert data.metrics.territories == [{"AT", 1}]
    assert [%{version: "1.0", count: 1}] = data.metrics.version_stats
  end

  test "context for drafts: known issues, outage and guardrails", %{tenant: tenant, app: app} do
    actor = admin_actor(tenant)
    known_issue_fixture(tenant, app, %{title: "Login"})
    {:ok, _} = VocManagement.start_outage(tenant.id, %{app_id: app.id, title: "Login-Störung", sla_hours: "2"}, actor)

    assert {:error, %{en: "Outage mode is already active for this app."}} =
             VocManagement.start_outage(tenant.id, %{app_id: app.id, title: "Again"}, actor)

    :ok =
      VocManagement.save_guardrails(
        tenant.id,
        %{app_id: app.id, medical_claims: true, custom_rules: "forbid: gratis"},
        actor
      )

    context = Context.for_app(tenant.id, app.id)
    assert [%{title: "Login"}] = context.known_issues
    assert %{title: "Login-Störung", sla_hours: 2} = context.outage
    assert context.guardrails.medical_claims
    assert context.outage_context =~ "Active outage mode: Login-Störung."
    assert context.guardrail_context =~ "Do not make medical or clinical efficacy claims"
    assert context.voc_context =~ "Forbidden wording: gratis"
    assert context.known_issue_context =~ "- Login; status=investigating"

    assert %{known_issues: [], outage: nil, guardrails: nil} = Context.for_app(tenant.id, "unknown-app")
  end

  test "run_tenant runs the steps in order and isolates failures", %{tenant: tenant} do
    assert {:ok, result} = Processing.run_tenant(tenant.id, %{})

    assert Map.keys(result) |> Enum.sort() ==
             ~w(feature_github_sync feature_requests followups github_sync incidents triage)a

    assert {:ok, result} = Processing.run_tenant(tenant.id, %{advanced: true, abuse: true, hourly: true})
    assert %{evaluated: 0} = result.severity_sla
    assert %{created: 0} = result.abuse
    assert %{checked: 0} = result.competitors
    assert %{checked: 0} = result.feedback_sources
  end
end
