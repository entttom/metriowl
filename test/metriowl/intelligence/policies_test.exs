defmodule MetriOwl.Intelligence.PoliciesTest do
  # Ash policies of the intelligence resources: tenant isolation (A vs. B), app access of restricted users, roles.
  use MetriOwl.DataCase, async: false

  import MetriOwl.IntelligenceFixtures

  alias MetriOwl.Intelligence.{
    CompetitorApp,
    FeedbackHub,
    FeedbackItem,
    Incident,
    IncidentReview,
    KnownIssue,
    ProductIntelligence,
    ReviewTriageState,
    TriageRule,
    Util
  }

  setup do
    a = TestTenants.a()
    b = TestTenants.b()
    app_a = app_fixture(a, %{name: "A1"})
    app_a2 = app_fixture(a, %{name: "A2"})
    app_b = app_fixture(b, %{name: "B1"})
    %{a: a, b: b, app_a: app_a, app_a2: app_a2, app_b: app_b}
  end

  test "users of tenant A never read tenant B data (even with B's schema passed)", %{a: a, b: b, app_b: app_b} do
    incident_fixture(b, app_b)
    known_issue_fixture(b, app_b)
    admin_a = admin_actor(a)

    # Own schema: B's rows are not there.
    assert Ash.read!(Incident, MetriOwl.Tenancy.opts(admin_a)) == []
    # Foreign schema with A's actor: forbidden by TenantMember (filtered to nothing).
    foreign = [actor: admin_a, tenant: MetriOwl.Tenancy.prefix(b.id)]
    assert Ash.read!(Incident, foreign) == []
    assert Ash.read!(KnownIssue, foreign) == []

    assert {:error, %Ash.Error.Forbidden{}} =
             Incident
             |> Ash.Changeset.for_create(:create, %{app_id: app_b.id, incident_key: "x", title: "x"})
             |> Ash.create(foreign)
  end

  test "restricted users only see rows of accessible apps (direct and via relationships)", %{
    a: a,
    app_a: app_a,
    app_a2: app_a2
  } do
    visible = incident_fixture(a, app_a)
    hidden = incident_fixture(a, app_a2)

    for incident <- [visible, hidden] do
      review = review_fixture(a, if(incident == visible, do: app_a, else: app_a2))
      create!(a, IncidentReview, %{incident_id: incident.id, review_id: review.id})

      create!(a, ReviewTriageState, %{
        review_id: review.id,
        priority: "high",
        route: "general",
        applied_at: DateTime.utc_now()
      })
    end

    {:ok, _} = MetriOwl.Intelligence.Triage.save_rule(a.id, %{name: "Global"}, "test")
    {:ok, _} = MetriOwl.Intelligence.Triage.save_rule(a.id, %{name: "Hidden", app_id: app_a2.id}, "test")

    user = restricted_user(a, [app_a.id])
    opts = as(a, user)

    assert [%{id: id}] = Ash.read!(Incident, opts)
    assert id == visible.id
    assert [%{incident_id: ^id}] = Ash.read!(IncidentReview, opts)
    assert [_] = Ash.read!(ReviewTriageState, opts)
    assert [%{name: "Global"}] = Ash.read!(TriageRule, opts)
    assert {:error, _} = ProductIntelligence.get_incident(a.id, hidden.id, actor(a, user))
  end

  test "editors may not change incidents; admins may", %{a: a, app_a: app_a} do
    incident = incident_fixture(a, app_a)
    editor = actor(a, user_fixture(a, %{role: "editor"}))

    assert {:error, %Ash.Error.Forbidden{}} =
             ProductIntelligence.set_incident_status(a.id, incident.id, "resolved", editor)

    assert :ok = ProductIntelligence.set_incident_status(a.id, incident.id, "resolved", admin_actor(a))
  end

  test "editors set triage state only for reviews of accessible apps", %{a: a, app_a: app_a, app_a2: app_a2} do
    own = review_fixture(a, app_a)
    other = review_fixture(a, app_a2)
    opts = as(a, restricted_user(a, [app_a.id]))
    attrs = &%{review_id: &1.id, priority: "urgent", route: "support", applied_at: DateTime.utc_now()}

    assert {:ok, _} = ReviewTriageState |> Ash.Changeset.for_create(:create, attrs.(own)) |> Ash.create(opts)

    assert {:error, %Ash.Error.Forbidden{}} =
             ReviewTriageState |> Ash.Changeset.for_create(:create, attrs.(other)) |> Ash.create(opts)
  end

  test "competitors are workspace-wide: hidden from restricted users", %{a: a, app_a: app_a} do
    {:ok, _} = FeedbackHub.save_competitor(a.id, %{name: "Rival", apple_id: "123"}, admin_actor(a))
    assert [_] = Ash.read!(CompetitorApp, as(a, user_fixture(a, %{role: "viewer"})))
    assert Ash.read!(CompetitorApp, as(a, restricted_user(a, [app_a.id]))) == []
  end

  test "feedback: app-less items admin-only, editors write feedback of their apps only", %{
    a: a,
    app_a: app_a,
    app_a2: app_a2
  } do
    admin = admin_actor(a)
    {:ok, global} = FeedbackHub.save_feedback_source(a.id, %{name: "Support", kind: "support"}, admin)

    {:ok, app_source} =
      FeedbackHub.save_feedback_source(a.id, %{name: "Beta A2", kind: "beta", app_id: app_a2.id}, admin)

    {:ok, global_item} = FeedbackHub.add_manual_feedback(a.id, %{source_id: global, body: "Global"}, admin)

    editor = actor(a, restricted_user(a, [app_a.id]))
    assert [] = Ash.read!(FeedbackItem, MetriOwl.Tenancy.opts(editor))

    assert {:error, _} = FeedbackHub.add_manual_feedback(a.id, %{source_id: app_source, body: "Nope"}, editor)
    assert {:error, _} = FeedbackHub.set_feedback_status(a.id, global_item, "triaged", editor)

    {:ok, item} =
      FeedbackHub.add_manual_feedback(a.id, %{source_id: global, app_id: app_a.id, body: "Mine", rating: "4"}, editor)

    assert :ok = FeedbackHub.set_feedback_status(a.id, item, "triaged", editor)
    assert [%{id: ^item, status: "triaged", rating: 4}] = Ash.read!(FeedbackItem, MetriOwl.Tenancy.opts(editor))

    incident = incident_fixture(a, app_a)

    assert :ok =
             FeedbackHub.link_feedback_item(
               a.id,
               %{feedback_item_id: item, entity_type: "incident", entity_id: incident.id},
               editor
             )

    other_incident = incident_fixture(a, app_a2)

    assert {:error, %{en: "Feedback and link target do not belong to the same app."}} =
             FeedbackHub.link_feedback_item(
               a.id,
               %{feedback_item_id: item, entity_type: "incident", entity_id: other_incident.id},
               admin
             )

    assert Util.one(a.id, from(f in "feedback_items", where: f.id == ^item, select: f.status)) == "linked"
  end

  test "feedback source validation and GitHub repository normalisation", %{a: a} do
    admin = admin_actor(a)

    assert {:error, %{en: "Invalid feedback source."}} =
             FeedbackHub.save_feedback_source(a.id, %{name: "x", kind: "rss"}, admin)

    assert {:error, %{en: "GitHub repository is missing."}} =
             FeedbackHub.save_feedback_source(a.id, %{name: "x", kind: "github_issues"}, admin)

    assert {:ok, "https://api.github.com/repos/acme/app"} =
             FeedbackHub.normalize_github_repository("https://github.com/acme/app.git")

    assert {:ok, "https://api.github.com/repos/acme/app"} = FeedbackHub.normalize_github_repository("acme/app/")
    assert {:error, _} = FeedbackHub.normalize_github_repository("https://gitlab.com/acme/app")

    {:ok, id} =
      FeedbackHub.save_feedback_source(
        a.id,
        %{name: "GH", kind: "github_issues", endpoint: "acme/app", token: "tok"},
        admin
      )

    [source] = FeedbackHub.list_sources(a.id)
    assert %{id: ^id, kind: "github_issues", repository: "acme/app"} = source
    refute Map.has_key?(source, :endpoint_encrypted)
    stored = Util.one(a.id, from(s in "feedback_sources", select: %{e: s.endpoint_encrypted, t: s.token_encrypted}))
    assert String.starts_with?(stored.e, "v2t.")
    assert String.starts_with?(stored.t, "v2t.")
  end

  test "competitor poll imports the iTunes RSS feed via the vendor host", %{a: a} do
    {:ok, id} = FeedbackHub.save_competitor(a.id, %{name: "Rival", apple_id: "999", country: "AT"}, admin_actor(a))
    test_pid = self()
    # Relativ zu heute: die Auswertung zählt nur die letzten 30 Tage.
    yesterday = DateTime.utc_now() |> DateTime.add(-86_400) |> DateTime.to_iso8601()

    Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
      send(test_pid, {:host, conn.host, conn.request_path})

      Req.Test.json(conn, %{
        feed: %{
          entry: [
            %{
              id: %{label: "r1"},
              "im:rating": %{label: "2"},
              title: %{label: "Langsam"},
              content: %{label: "Die App ist langsam geworden"},
              author: %{name: %{label: "Kim"}},
              updated: %{label: yesterday}
            }
          ]
        }
      })
    end)

    assert {:ok, %{created: 1}} = FeedbackHub.poll_competitor(a.id, id)
    assert_receive {:host, "itunes.apple.com", "/at/rss/customerreviews/page=1/id=999/sortBy=mostRecent/json"}
    assert {:ok, %{created: 0}} = FeedbackHub.poll_competitor(a.id, id)

    [intel] = FeedbackHub.competitor_intelligence(a.id)
    assert %{reviews_30d: 1, average_rating: 2.0, low_share: 1.0} = intel
    assert Enum.any?(intel.top_phrases, &(&1.phrase == "langsam"))
  end
end
