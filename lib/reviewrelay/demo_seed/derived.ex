defmodule ReviewRelay.DemoSeed.Derived do
  @moduledoc """
  Product decisions on top of the data the processing pass derived (steps 8–10 of `src/scripts/demo-seed.ts`),
  through the areas' domain functions where they exist: promote the crash incident to a known issue and start
  outage mode, monitor the sync incident, a resolved historical incident, feature-request statuses, roadmap and
  decisions, feedback links, quality-gate results, a support hand-off, a detail request, an evidence pack, in-app
  notifications and audit activity. `finish/1` (after the second pass) adds the follow-up campaign and makes
  notification times and read states realistic.
  """

  import Ecto.Query, only: [from: 2]

  alias ReviewRelay.DemoSeed.Rand
  alias ReviewRelay.DemoSeed.Reviews, as: R
  alias ReviewRelay.Intelligence.{FeatureRequests, FeedbackHub, Followups, ProductIntelligence, VocManagement}
  alias ReviewRelay.Notifications.{Core, DraftReady, ReviewAlerts}
  alias ReviewRelay.Repo

  @day 86_400
  @hour 3_600

  @doc "Runs after the first processing pass."
  def run(ctx) do
    incidents = incidents(ctx)
    feature_requests(ctx)
    feedback_links(ctx)
    quality_gates(ctx)
    handoff_and_details(ctx)
    evidence(ctx, incidents)
    notifications(ctx)
    activity(ctx)
    :ok
  end

  @doc "Runs after the second processing pass."
  def finish(ctx) do
    followup_campaign(ctx)
    status_and_anomalies(ctx)
    notification_times(ctx)
    :ok
  end

  # Store-status tab: a (disabled) example status source with one active and one resolved event, and abuse/anomaly
  # signals, added after the processing passes.
  defp status_and_anomalies(ctx) do
    integration = Ash.UUID.generate()
    created = R.ago(ctx.now, 60 * @day)

    Repo.insert_all(
      "service_status_integrations",
      [
        %{
          id: integration,
          app_id: ctx.apps.budget.id,
          name: "Bankdienstleister (Statuspage)",
          provider: "statuspage",
          url: "https://status.example.com/api/v2/summary.json",
          # Example source: never polled (the URL is a placeholder).
          enabled: false,
          created_at: created,
          updated_at: created
        }
      ],
      prefix: ctx.prefix
    )

    events = [
      {"degraded_performance", "Verzögerte Kontoabrufe bei einzelnen Sparkassen", 6 * @hour, nil},
      {"resolved", "Wartungsarbeiten an der PSD2-Schnittstelle", 9 * @day, 9 * @day - 3 * @hour}
    ]

    R.insert_chunks(
      Enum.map(events, fn {state, title, started, resolved} ->
        %{
          id: Ash.UUID.generate(),
          integration_id: integration,
          external_id: "demo-#{started}",
          state: state,
          title: title,
          detail: "Gemeldet über die Statusseite des Bankdienstleisters.",
          started_at: R.ago(ctx.now, started),
          resolved_at: resolved && R.ago(ctx.now, resolved),
          source_url: "https://status.example.com",
          created_at: R.ago(ctx.now, started),
          updated_at: R.ago(ctx.now, resolved || started)
        }
      end),
      ctx,
      "service_status_events"
    )

    signals = [
      {ctx.apps.pulse.id, "rating_spike", 0.82, "warning", "open",
       "Ungewöhnlich viele 1★-Bewertungen innerhalb von 48 Stunden nach Release 4.0.0.", 1},
      {ctx.apps.budget.id, "duplicate_text_cluster", 0.64, "info", "dismissed",
       "Drei nahezu identische Texte aus derselben Region – vermutlich kein Missbrauch.", 12}
    ]

    R.insert_chunks(
      Enum.map(signals, fn {app_id, type, score, severity, state, summary, days} ->
        at = R.ago(ctx.now, days * @day)

        %{
          id: Ash.UUID.generate(),
          app_id: app_id,
          window_start: DateTime.to_iso8601(R.ago(at, 2 * @day)),
          window_end: DateTime.to_iso8601(at),
          signal_type: type,
          score: score,
          severity: severity,
          summary: summary,
          evidence_json: Jason.encode!(%{reviewCount: 6, baseline: 1.2}),
          state: state,
          created_at: at,
          updated_at: at
        }
      end),
      ctx,
      "abuse_signals"
    )
  end

  # ------------------------------------------------------------------------------------------------ incidents

  defp incidents(ctx) do
    t = ctx.tenant_id
    %{pulse: pulse, budget: budget} = ctx.apps

    crash =
      first_id(
        ctx,
        from(i in "incidents",
          where: i.app_id == ^pulse.id and i.app_version == "4.0.0" and i.label_id == ^ctx.labels["crash"],
          select: i.id
        )
      )

    crash_issue =
      if crash do
        {:ok, known_issue_id} = ProductIntelligence.promote_incident(t, crash, ctx.actor)
        Followups.link_incident_reviews(t, known_issue_id, crash)

        R.ok!(
          VocManagement.start_outage(
            t,
            %{
              app_id: pulse.id,
              incident_id: crash,
              title: "Absturz beim Workout-Start (4.0.0)",
              guidance: "Bekanntes Problem bestätigen, Hotfix 4.0.1 ist bei Apple in Prüfung. Kein Datum versprechen.",
              sla_hours: 2
            },
            ctx.actor
          )
        )

        known_issue_id
      end

    sync =
      first_id(
        ctx,
        from(i in "incidents",
          where: i.app_id == ^budget.id and i.status == "open",
          order_by: [desc: i.review_count],
          select: i.id
        )
      )

    if sync, do: R.ok!(ProductIntelligence.set_incident_status(t, sync, "monitoring", ctx.actor))

    historical_incident(ctx)
    %{crash: crash, crash_issue: crash_issue, sync: sync}
  end

  defp historical_incident(ctx) do
    pulse = ctx.apps.pulse
    label = ctx.labels["performance"]
    id = Ash.UUID.generate()
    created = R.ago(ctx.now, 52 * @day)
    resolved = R.ago(ctx.now, 29 * @day)

    Repo.insert_all(
      "incidents",
      [
        %{
          id: id,
          app_id: pulse.id,
          incident_key: "#{pulse.id}:#{label}:3.9.0",
          title: "Performance · Version 3.9.0",
          summary: "Langsamer App-Start nach 3.9.0 – mit 3.9.1 behoben.",
          status: "resolved",
          severity: "warning",
          app_version: "3.9.0",
          label_id: label,
          review_count: 4,
          created_at: created,
          updated_at: resolved,
          resolved_at: resolved
        }
      ],
      prefix: ctx.prefix
    )

    reviews =
      ctx.reviews
      |> Enum.filter(&(&1.app_key == :pulse and &1.version == "3.9.0" and &1.rating <= 3))
      |> Enum.take(4)

    R.insert_chunks(
      Enum.map(reviews, &%{id: Ash.UUID.generate(), incident_id: id, review_id: &1.id, created_at: created}),
      ctx,
      "incident_reviews"
    )

    Repo.insert_all(
      "incident_intelligence",
      [
        %{
          incident_id: id,
          root_cause_hypothesis: "Neue Bildbibliothek lädt beim Start alle Trainingsbilder synchron (3.9.0).",
          confidence_score: 78,
          first_signal_at: created,
          time_to_signal_minutes: 95,
          canary_score: 64,
          suggested_actions_json:
            Jason.encode!([
              "Bilder verzögert laden",
              "Startzeit im Release-Gate messen",
              "Betroffene Reviews nachfassen"
            ]),
          updated_at: resolved
        }
      ],
      prefix: ctx.prefix
    )
  end

  # ------------------------------------------------------------------------------------------------ feature requests

  defp feature_requests(ctx) do
    t = ctx.tenant_id

    rows =
      Repo.all(
        from(f in "feature_requests", order_by: [desc: f.review_count, asc: f.created_at], select: {f.id, f.app_id}),
        prefix: ctx.prefix
      )

    rows
    |> Enum.take(3)
    |> Enum.zip(["planned", "in_progress", "shipped"])
    |> Enum.each(fn {{id, _}, status} -> R.ok!(FeatureRequests.update(t, id, %{status: status}, ctx.actor)) end)

    case rows do
      [{top, _} | rest] ->
        R.ok!(
          VocManagement.save_roadmap_link(
            t,
            %{feature_request_id: top, milestone: "Q1 2027", target_version: "4.2.0", status: "planned"},
            ctx.actor
          )
        )

        R.ok!(
          VocManagement.record_decision(
            t,
            %{
              entity_type: "feature_request",
              entity_id: top,
              decision: "planned",
              rationale: "Häufigster Wunsch über alle Sprachen, passt zur Q1-Roadmap."
            },
            ctx.actor
          )
        )

        case Enum.at(rest, 2) do
          {id, _} ->
            R.ok!(
              VocManagement.record_decision(
                t,
                %{
                  entity_type: "feature_request",
                  entity_id: id,
                  decision: "needs_investigation",
                  rationale: "Aufwand mit dem Plattform-Team abschätzen."
                },
                ctx.actor
              )
            )

          nil ->
            :ok
        end

      [] ->
        :ok
    end

    R.ok!(
      VocManagement.record_decision(
        t,
        %{
          entity_type: "known_issue",
          entity_id: ctx.known_issues.bank,
          decision: "accepted",
          rationale: "Kritisch für Bestandskunden, Hotfix 2.15.4 eingeplant."
        },
        ctx.actor
      )
    )
  end

  defp feedback_links(ctx) do
    pulse_feature =
      first_id(
        ctx,
        from(f in "feature_requests",
          where: f.app_id == ^ctx.apps.pulse.id,
          order_by: [desc: f.review_count],
          select: f.id
        )
      )

    for {item, link} <- ctx.feedback_items, link do
      {type, id} =
        case link do
          :feature -> {"feature_request", pulse_feature}
          key -> {"known_issue", ctx.known_issues[key]}
        end

      if id,
        do:
          R.ok!(
            FeedbackHub.link_feedback_item(
              ctx.tenant_id,
              %{feedback_item_id: item, entity_type: type, entity_id: id},
              ctx.actor
            )
          )
    end
  end

  # ------------------------------------------------------------------------------------------------ review work

  # Stored quality-gate results (OpenAI is not configured in the demo, so the semantic check result is stored as a
  # plausible past result): pass for most, one warning and one block on the drafts awaiting approval.
  defp quality_gates(ctx) do
    drafts =
      Repo.all(
        from(d in "review_drafts",
          where: d.status in ["awaiting_approval", "draft", "approved"],
          order_by: [asc: d.created_at],
          select: %{id: d.id, review_id: d.review_id, status: d.status, created_at: d.created_at}
        ),
        prefix: ctx.prefix
      )

    awaiting = Enum.filter(drafts, &(&1.status == "awaiting_approval"))

    special =
      case awaiting do
        [block, warning | _] -> %{block.id => :block, warning.id => :warning}
        [block] -> %{block.id => :block}
        [] -> %{}
      end

    rows =
      drafts
      |> Enum.filter(&(&1.status == "awaiting_approval" or Rand.chance(0.5)))
      |> Enum.map(fn draft ->
        {status, issues} = gate(Map.get(special, draft.id, :pass))

        %{
          id: Ash.UUID.generate(),
          draft_id: draft.id,
          review_id: draft.review_id,
          status: status,
          issues_json: Jason.encode!(issues),
          model: "gpt-5.4-mini",
          checked_at: NaiveDateTime.add(draft.created_at, 90, :second)
        }
      end)

    R.insert_chunks(rows, ctx, "quality_gate_results")

    # The blocked draft carries the refund promise the gate found.
    promise = " Wir erstatten dir den Kaufpreis selbstverständlich zurück."

    for {id, :block} <- special do
      Repo.update_all(
        from(d in "review_drafts", where: d.id == ^id, update: [set: [body: fragment("? || ?", d.body, ^promise)]]),
        [],
        prefix: ctx.prefix
      )
    end
  end

  defp gate(:pass), do: {"pass", []}

  defp gate(:warning),
    do:
      {"warning",
       [
         %{
           severity: "warning",
           code: "tone_mismatch",
           message: "Die Antwort wirkt förmlicher als der konfigurierte Ton („herzlich, locker, per Du“)."
         }
       ]}

  defp gate(:block),
    do:
      {"block",
       [
         %{
           severity: "block",
           code: "refund_promise",
           message: "Die Antwort enthält ein Rückerstattungsversprechen, das durch die Policy-Guardrails untersagt ist."
         }
       ]}

  defp handoff_and_details(ctx) do
    pricing = Enum.filter(ctx.reviews, &(&1.topic == "pricing" and &1.status in ["new", "notified", "draft_ready"]))

    case pricing do
      [review | rest] ->
        {:ok, %{id: handoff_id}} = ReviewRelay.Public.SupportHandoffs.create(ctx.actor, review.id, 14)

        Repo.insert_all(
          "support_handoff_submissions",
          [
            %{
              id: Ash.UUID.generate(),
              handoff_id: handoff_id,
              email_encrypted: ReviewRelay.Crypto.encrypt_secret(ctx.tenant_id, "kunde@example.org"),
              details: "Abbuchung am 12. des Monats doppelt, Bestellnummer liegt dem Support vor.",
              device: "iPhone 15, iOS 18.1",
              app_version: review.version,
              submitted_at: R.ago(ctx.now, 5 * @hour)
            }
          ],
          prefix: ctx.prefix
        )

        detail_request(ctx, Enum.at(rest, 0) || review)

      [] ->
        :ok
    end
  end

  defp detail_request(ctx, review) do
    at = R.ago(ctx.now, 20 * @hour)

    Repo.insert_all(
      "review_detail_requests",
      [
        %{
          id: Ash.UUID.generate(),
          review_id: review.id,
          question: "Welches Gerät und welche App-Version nutzt du? Dann können wir die Abbuchung prüfen.",
          missing_field: "device",
          state: "drafted",
          created_by_user_id: ctx.users.editor.id,
          created_at: at,
          updated_at: at
        }
      ],
      prefix: ctx.prefix
    )
  end

  defp evidence(ctx, %{crash: crash}) when is_binary(crash) do
    R.ok!(VocManagement.generate_evidence_pack(ctx.tenant_id, "incident", crash, ctx.actor))
  end

  defp evidence(_ctx, _incidents), do: :ok

  # ------------------------------------------------------------------------------------------------ notifications

  defp notifications(ctx) do
    t = ctx.tenant_id
    ReviewAlerts.process_new_reviews(t)
    ReviewAlerts.process_sla(t)
    DraftReady.process(t)

    stored =
      ReviewRelay.Reviews.Review
      |> Ash.read!(ReviewRelay.Tenancy.system_opts(t))
      |> Map.new(&{&1.id, &1})

    for review <- ctx.reviews,
        review.assigned_user_id,
        review.status in ~w(new notified draft_ready awaiting_approval error),
        DateTime.diff(ctx.now, review.created_at) < 5 * @day do
      Core.notify_assignment(t, stored[review.id], review.assigned_user_id)
    end

    for review <- ctx.reviews, review.status == "awaiting_approval" do
      Core.notify_approval_required(t, stored[review.id], nil, ctx.users.editor.id)
    end

    for review <- ctx.reviews, review.status == "error" do
      Core.notify_publish_error(t, stored[review.id], "Telegram-Benachrichtigung fehlgeschlagen: chat not found")
    end

    :ok
  end

  defp notification_times(ctx) do
    now = DateTime.to_naive(ctx.now)
    cutoff = DateTime.to_naive(R.ago(ctx.now, 2 * @day))

    Repo.update_all(
      from(n in "notifications",
        join: r in "reviews",
        on: r.id == n.review_id,
        update: [
          set: [
            created_at: fragment("LEAST(? + interval '7 minutes', ?)", r.created_at, ^now),
            updated_at: fragment("LEAST(? + interval '7 minutes', ?)", r.created_at, ^now)
          ]
        ]
      ),
      [],
      prefix: ctx.prefix
    )

    # Older notifications read (open approvals stay unread), recent ones unread, so the bell shows a realistic count.
    Repo.update_all(
      from(n in "notifications",
        where:
          (n.created_at < ^cutoff and n.type != "approval_required") or
            n.type in ["sla_warning", "trend_alert", "report"],
        update: [set: [read_at: fragment("? + interval '2 hours'", n.created_at)]]
      ),
      [],
      prefix: ctx.prefix
    )
  end

  # ------------------------------------------------------------------------------------------------ activity

  defp activity(ctx) do
    logins =
      for {user, count} <- [admin: 14, editor: 10, viewer: 3], i <- 1..count do
        at = R.ago(ctx.now, (i * 2.5 + Rand.float()) * @day)

        %{
          id: Ash.UUID.generate(),
          event: "user.login",
          entity_type: "user",
          entity_id: ctx.users[user].id,
          detail: Jason.encode!(%{method: "password", demoSeed: true}),
          actor: "web:#{user}@#{ctx.email_domain}",
          user_id: ctx.users[user].id,
          created_at: at
        }
      end

    settings =
      [
        {"settings.sla_updated", "app", ctx.apps.pulse.id, 60},
        {"triage_rule.created", "triage_rule", nil, 75},
        {"approval_policy.created", "approval_policy", nil, 70},
        {"template.created", "response_template", nil, 80},
        {"settings.ai_privacy_updated", "ai_privacy", nil, 60}
      ]
      |> Enum.map(fn {event, type, id, days} ->
        %{
          id: Ash.UUID.generate(),
          event: event,
          entity_type: type,
          entity_id: id,
          detail: Jason.encode!(%{demoSeed: true}),
          actor: "web:admin@#{ctx.email_domain}",
          user_id: ctx.users.admin.id,
          created_at: R.ago(ctx.now, days * @day)
        }
      end)

    R.insert_chunks(logins ++ settings, ctx, "audit_logs")
  end

  # ------------------------------------------------------------------------------------------------ follow-up

  # Follow-up campaign for the fixed shopping-list issue: created by the intelligence area, drafts stored as the
  # AI would have written them (OpenAI is not configured in the demo).
  defp followup_campaign(ctx) do
    with {:ok, campaign_id} <- Followups.create_campaign(ctx.tenant_id, ctx.known_issues.list, ctx.actor) do
      items =
        Repo.all(
          from(c in "followup_campaign_reviews",
            join: r in "reviews",
            on: r.id == c.review_id,
            where: c.campaign_id == ^campaign_id,
            select: %{id: c.id, review_id: c.review_id, lang: r.detected_language}
          ),
          prefix: ctx.prefix
        )

      now = ctx.now

      for item <- items do
        draft_id = Ash.UUID.generate()

        body =
          if item.lang == "de",
            do:
              "Gute Nachrichten: Mit Version 5.2.0 synchronisiert die Einkaufsliste wieder zuverlässig zwischen deinen Geräten. Danke für deine Geduld!",
            else:
              "Good news: since version 5.2.0 the shopping list syncs reliably between your devices again. Thanks for your patience!"

        Repo.insert_all(
          "review_drafts",
          [
            %{
              id: draft_id,
              review_id: item.review_id,
              body: body,
              human_instruction: "followup:#{ctx.known_issues.list}",
              status: "draft",
              version_number: 1,
              source: "ai_followup",
              created_by_user_id: ctx.users.admin.id,
              created_at: now,
              updated_at: now
            }
          ],
          prefix: ctx.prefix
        )

        Repo.update_all(
          from(c in "followup_campaign_reviews", where: c.id == ^item.id),
          [set: [draft_id: draft_id, status: "draft_ready", updated_at: now]],
          prefix: ctx.prefix
        )
      end

      Repo.update_all(
        from(c in "followup_campaigns", where: c.id == ^campaign_id),
        [set: [status: "complete", draft_count: length(items), updated_at: now]],
        prefix: ctx.prefix
      )
    end

    :ok
  end

  defp first_id(ctx, query), do: query |> Ecto.Query.limit(1) |> Repo.one(prefix: ctx.prefix)
end
