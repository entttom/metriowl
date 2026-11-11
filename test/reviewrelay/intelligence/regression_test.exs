defmodule ReviewRelay.Intelligence.RegressionTest do
  # Port of the intelligence cases of src/scripts/review-regression-test.ts (test names cite the TS case).
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.IntelligenceFixtures
  require Ash.Query

  alias ReviewRelay.Intelligence.{
    AbuseDetection,
    AbuseSignal,
    FeedbackHub,
    ProductIntelligence,
    SeveritySla,
    Stopwords,
    Triage,
    Util
  }

  alias ReviewRelayWeb.IntelI18n

  setup do
    ReviewRelay.TestDNS.reset()
    on_exit(&ReviewRelay.TestDNS.reset/0)
    tenant = TestTenants.a()
    %{tenant: tenant, app: app_fixture(tenant)}
  end

  test "generic feedback import: saveFeedbackSource + pollFeedbackSource persist the JSON fixture (L36)", %{
    tenant: tenant
  } do
    Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
      Req.Test.json(conn, %{
        items: [
          %{
            id: "fixture-1",
            title: "Imported feedback",
            body: "Generic feedback import works",
            rating: 4,
            author: "Fixture",
            created_at: "2026-08-27T12:00:00.000Z"
          }
        ]
      })
    end)

    {:ok, source_id} =
      FeedbackHub.save_feedback_source(
        tenant.id,
        %{name: "Fixture JSON", kind: "other", endpoint: "https://feedback.example.com/feedback", enabled: true},
        admin_actor(tenant)
      )

    assert {:ok, %{created: 1, updated: 0}} = FeedbackHub.poll_feedback_source(tenant.id, source_id)

    item =
      sql_one(
        tenant,
        from(f in "feedback_items",
          where: f.source_id == ^source_id and f.external_id == "fixture-1",
          select: %{title: f.title, body: f.body, status: f.status, rating: f.rating}
        )
      )

    assert item == %{title: "Imported feedback", body: "Generic feedback import works", status: "new", rating: 4}
    # The same items are not imported twice.
    assert {:ok, %{created: 0}} = FeedbackHub.poll_feedback_source(tenant.id, source_id)
  end

  test "idempotent severity SLA: escalates a critical review, re-run keeps the breach marker (L336)", %{
    tenant: tenant,
    app: app
  } do
    review = review_fixture(tenant, app, %{rating: 1, title: "ÜBERWEISUNG kaputt", body: "Österreich", status: "new"})
    insight_fixture(tenant, review, %{severity_score: 90})

    assert SeveritySla.apply(tenant.id).escalated >= 1

    state =
      sql_one(
        tenant,
        from(s in "review_triage_state", where: s.review_id == ^review.id, select: %{p: s.priority, rule: s.rule_id})
      )

    assert state == %{p: "urgent", rule: nil}

    breached_at = ~U[2026-10-31 10:00:00.000000Z]

    Util.update_all(tenant.id, from(r in "reviews", where: r.id == ^review.id), sla_breached_at: breached_at)

    assert SeveritySla.apply(tenant.id).escalated == 0

    stored = sql_one(tenant, from(r in "reviews", where: r.id == ^review.id, select: r.sla_breached_at))
    assert NaiveDateTime.compare(stored, DateTime.to_naive(breached_at)) == :eq
  end

  test "resolved incidents are not resurrected by the next detection run (L462)", %{tenant: tenant, app: app} do
    label = label_fixture(tenant, %{name: "Sync", slug: "bi-sync"})

    for _ <- 1..4 do
      review =
        review_fixture(tenant, app, %{
          rating: 1,
          body: "Synchronisation stürzt ständig ab",
          app_version: "9.0",
          apple_created_at: days_ago(1)
        })

      assign_label(tenant, review, label)
    end

    ProductIntelligence.detect_incidents(tenant.id)

    incident =
      sql_one(tenant, from(i in "incidents", where: i.app_id == ^app.id and i.status == "open", select: i.id))

    assert incident
    :ok = ProductIntelligence.set_incident_status(tenant.id, incident, "resolved", "system")
    ProductIntelligence.detect_incidents(tenant.id)

    refute sql_one(tenant, from(i in "incidents", where: i.app_id == ^app.id and i.status != "resolved", select: i.id)),
           "Resolved incident was immediately re-created from the same reviews"
  end

  test "dismissed abuse signal is not re-raised by the next detection run (L462)", %{tenant: tenant, app: app} do
    for _ <- 1..10 do
      review_fixture(tenant, app, %{
        rating: 1,
        body: "Identical campaign text for abuse detection",
        apple_created_at: days_ago(0.1)
      })
    end

    assert AbuseDetection.detect(tenant.id).created >= 1

    for signal <- Ash.read!(AbuseSignal, ReviewRelay.Tenancy.system_opts(tenant.id)),
        do: :ok = AbuseDetection.set_state(tenant.id, signal.id, "dismissed")

    AbuseDetection.detect(tenant.id)

    open =
      AbuseSignal
      |> Ash.Query.filter(app_id == ^app.id and state == "open")
      |> Ash.read!(ReviewRelay.Tenancy.system_opts(tenant.id))

    assert open == [], "Dismissed abuse signal was re-raised by the next detection run"
  end

  test "governance: a manual incident status is recorded as a human decision the adaptive threshold respects (L502)", %{
    tenant: tenant,
    app: app
  } do
    incident = incident_fixture(tenant, app, %{status: "open", severity: "warning", review_count: 50})
    actor = admin_actor(tenant)

    :ok = ProductIntelligence.set_incident_status(tenant.id, incident.id, "monitoring", actor)

    log =
      sql_one(
        tenant,
        from(l in "audit_logs",
          where: l.entity_type == "incident" and l.entity_id == ^incident.id and l.event == "incident.status_changed",
          select: %{actor: l.actor, detail: l.detail}
        )
      )

    # applyAdaptiveIncidentGovernance skips incidents with a status_changed entry whose actor is not system/worker.
    refute log.actor in ["system", "worker"]
    assert Jason.decode!(log.detail) == %{"from" => "open", "to" => "monitoring"}
    assert sql_one(tenant, from(i in "incidents", where: i.id == ^incident.id, select: i.status)) == "monitoring"
  end

  test "triage rules never downgrade an automatic outage/severity escalation (L502)", %{tenant: tenant, app: app} do
    review = review_fixture(tenant, app, %{rating: 1, body: "x", status: "new"})
    now = DateTime.utc_now()

    ReviewRelay.Repo.insert_all(
      "review_triage_state",
      [%{review_id: review.id, rule_id: nil, priority: "urgent", route: "support", applied_at: now, updated_at: now}],
      prefix: ReviewRelay.Tenancy.prefix(tenant.id)
    )

    {:ok, _} =
      Triage.save_rule(
        tenant.id,
        %{name: "Regression low ratings", app_id: app.id, max_rating: 2, priority: "high", route: "general"},
        "test"
      )

    Triage.apply_rules(tenant.id)

    state =
      sql_one(
        tenant,
        from(s in "review_triage_state",
          where: s.review_id == ^review.id,
          select: %{rule_id: s.rule_id, priority: s.priority, route: s.route}
        )
      )

    assert state == %{rule_id: nil, priority: "urgent", route: "support"}
  end

  test "intel text localisation (L502, L524)" do
    assert IntelI18n.text("App-übergreifendes Muster: Sync", "en") == "Cross-app pattern: Sync"
    assert IntelI18n.text("App-übergreifendes Muster: Sync", "de") == "App-übergreifendes Muster: Sync"

    # inbox notifications are stored in German and shown in English to English-locale users
    assert IntelI18n.text("SLA überschritten: Pulse Fitness", "en") == "SLA breached: Pulse Fitness"

    assert IntelI18n.text("4★ Review · Entwurf Version 1 ist bereit zur Prüfung.", "en") ==
             "4★ review · draft version 1 is ready for review."

    assert IntelI18n.text("SLA überschritten: Pulse Fitness", "de") == "SLA überschritten: Pulse Fitness"

    assert IntelI18n.text("Known Issue „Crash“: behoben in Version 9.1.", "en") ==
             "Known issue “Crash”: fixed in version 9.1."

    assert IntelI18n.text("6 negative Reviews in den letzten 7 Tagen · Ø 1,33 Sterne · Version 4.0.0.", "en") ==
             "6 negative reviews in the last 7 days · avg 1.33 stars · version 4.0.0."

    assert IntelI18n.text("Adaptiver Schwellenwert: 6 Reviews in 7 Tagen", "en") ==
             "Adaptive threshold: 6 reviews in 7 days"

    assert IntelI18n.text("Known Issue „Login“: in Bearbeitung, Fix für Version 2.0 vorgesehen.", "en") ==
             "Known issue “Login”: in progress, fix planned for version 2.0."

    assert IntelI18n.value(%{"steps" => ["Regression prüfen", 3]}, "en") == %{"steps" => ["Check for a regression", 3]}
    assert IntelI18n.text(nil, "en") == nil
  end

  test "stopword-free tokens keep German umlauts (NFC) (L462, L524)" do
    stop = Stopwords.set()
    assert Enum.all?(~w(nach dem die the and), &MapSet.member?(stop, &1))
    refute MapSet.member?(stop, "stürzt")
    refute MapSet.member?(stop, "crash")

    tokens = Util.words("Nach dem Update stürzt die App nach dem Start ab", stop)
    assert "stürzt" in tokens
    refute Enum.any?(tokens, &(&1 in ["nach", "dem", "die"]))
    # Decomposed input (NFD) is normalised to NFC before tokenising.
    assert "stürzt" in Util.words(:unicode.characters_to_nfd_binary("Stürzt ständig"), stop)
  end

  describe "GitHub feedback sync (L591 perf guard)" do
    setup %{tenant: tenant} do
      {:ok, agent} = Agent.start_link(fn -> %{issues: [], comment_calls: 0} end)
      base = System.system_time(:millisecond) - 3_600_000

      issues =
        for i <- 1..(FeedbackHub.github_comment_fetches_per_run() + 5) do
          at = iso(base + i)

          %{
            id: i,
            number: i,
            title: "Issue #{i}",
            body: "Body",
            state: "open",
            comments: 3,
            created_at: at,
            updated_at: at,
            user: %{login: "u"}
          }
        end

      Agent.update(agent, &%{&1 | issues: issues})
      Req.Test.stub(ReviewRelay.ExternalHTTP, &fake_github(&1, agent))

      {:ok, source_id} =
        FeedbackHub.save_feedback_source(
          tenant.id,
          %{name: "GitHub perf", kind: "github_issues", endpoint: "perf-org/perf-repo"},
          "test"
        )

      %{agent: agent, source_id: source_id}
    end

    test "comment budget, comment backfill, no refetch of unchanged comments, cursor continues large backlogs", %{
      tenant: tenant,
      agent: agent,
      source_id: source_id
    } do
      omitted = fn ->
        sql_one(
          tenant,
          from(f in "feedback_items",
            where: f.source_id == ^source_id and like(f.metadata_json, ~s(%"comments_omitted":true%)),
            select: count()
          )
        )
      end

      calls = fn -> Agent.get(agent, & &1.comment_calls) end
      count = fn -> sql_one(tenant, from(f in "feedback_items", where: f.source_id == ^source_id, select: count())) end

      assert {:ok, _} = FeedbackHub.poll_feedback_source(tenant.id, source_id)
      assert omitted.() == 5
      assert calls.() == FeedbackHub.github_comment_fetches_per_run()

      assert {:ok, _} = FeedbackHub.poll_feedback_source(tenant.id, source_id)
      assert omitted.() == 0, "Omitted GitHub comments were not back-filled"

      before = calls.()
      assert {:ok, _} = FeedbackHub.poll_feedback_source(tenant.id, source_id)
      assert calls.() == before, "Unchanged GitHub comments were fetched again"

      burst = FeedbackHub.github_incremental_pages_per_run() * 100 + 150
      start = System.system_time(:millisecond) + 1000

      Agent.update(agent, fn state ->
        extra =
          for i <- 0..(burst - 1) do
            id = 1000 + i
            at = iso(start + i)

            %{
              id: id,
              number: id,
              title: "Burst #{i}",
              body: "Body",
              state: "open",
              comments: 0,
              created_at: at,
              updated_at: at,
              user: %{login: "u"}
            }
          end

        %{state | issues: state.issues ++ extra}
      end)

      total = Agent.get(agent, &length(&1.issues))

      cursor = fn ->
        sql_one(tenant, from(s in "feedback_sources", where: s.id == ^source_id, select: s.github_sync_cursor))
      end

      assert {:ok, _} = FeedbackHub.poll_feedback_source(tenant.id, source_id)
      assert cursor.(), "Incremental GitHub sync did not persist a continuation cursor"
      assert count.() < total

      assert {:ok, _} = FeedbackHub.poll_feedback_source(tenant.id, source_id)
      assert count.() == total, "GitHub issues beyond the per-run page budget were dropped"
      assert cursor.() == nil
    end

    test "comment backfill queue is served by the partial index feedback_items_comment_backfill_idx", %{tenant: tenant} do
      prefix = ReviewRelay.Tenancy.prefix(tenant.id)

      ReviewRelay.Repo.transaction(fn ->
        ReviewRelay.Repo.query!("SET LOCAL enable_seqscan = off")

        %{rows: rows} =
          ReviewRelay.Repo.query!(
            ~s{EXPLAIN SELECT id, metadata_json FROM "#{prefix}".feedback_items WHERE source_id = $1 AND (metadata_json LIKE '%"comments_omitted":true%' OR metadata_json LIKE '%"comments_omitted":1%') ORDER BY updated_at DESC LIMIT 40},
            ["s"]
          )

        assert rows |> List.flatten() |> Enum.join(" ") =~ "feedback_items_comment_backfill_idx"
      end)
    end
  end

  test "active incident lookup uses the partial unique index incidents_active_key_unique (L591)", %{tenant: tenant} do
    prefix = ReviewRelay.Tenancy.prefix(tenant.id)

    ReviewRelay.Repo.transaction(fn ->
      ReviewRelay.Repo.query!("SET LOCAL enable_seqscan = off")

      %{rows: rows} =
        ReviewRelay.Repo.query!(
          ~s{EXPLAIN SELECT id FROM "#{prefix}".incidents WHERE app_id = $1 AND incident_key = $2 AND status != 'resolved' LIMIT 1},
          ["a", "k"]
        )

      assert rows |> List.flatten() |> Enum.join(" ") =~ "incidents_active_key_unique"
    end)
  end

  defp iso(ms), do: ms |> DateTime.from_unix!(:millisecond) |> DateTime.to_iso8601()

  # Fake GitHub issues API (since/direction/page semantics of GET /repos/{repo}/issues and the comments endpoint).
  defp fake_github(conn, agent) do
    state = Agent.get(agent, & &1)

    case Regex.run(~r{/issues/(\d+)/comments$}, conn.request_path) do
      [_, number] ->
        Agent.update(agent, &%{&1 | comment_calls: &1.comment_calls + 1})
        issue = Enum.find(state.issues, &(&1.number == String.to_integer(number)))

        Req.Test.json(
          conn,
          for(i <- 1..min(100, issue.comments)//1, do: %{id: i, body: "comment #{i}", user: %{login: "c"}})
        )

      nil ->
        params = URI.decode_query(conn.query_string)
        since = params["since"]
        page = String.to_integer(params["page"] || "1")
        per = String.to_integer(params["per_page"] || "30")

        sorted =
          state.issues
          |> Enum.filter(&(is_nil(since) or &1.updated_at >= since))
          |> Enum.sort_by(&{&1.updated_at, &1.id}, if(params["direction"] == "asc", do: :asc, else: :desc))

        Req.Test.json(conn, sorted |> Enum.drop((page - 1) * per) |> Enum.take(per))
    end
  end
end
