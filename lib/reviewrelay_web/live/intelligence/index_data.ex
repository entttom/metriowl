defmodule ReviewRelayWeb.IntelligenceLive.IndexData do
  @moduledoc """
  Data of the `/intelligence` tabs (the queries of `src/components/intelligence/*Tab.tsx`). Every query is limited to
  the apps in `scope.ids` (the viewer's accessible apps); entity lists additionally go through the Ash policies.
  """

  import Ecto.Query

  alias ReviewRelay.Intelligence.{
    AbuseDetection,
    FeedbackHub,
    ProductIntelligence,
    ReleaseSignals,
    StatusSources,
    Util,
    VocManagement
  }

  @doc "Active incidents of the visible apps (tab count)."
  def active_incident_count(%{ids: []}), do: 0

  def active_incident_count(scope) do
    Util.one(
      scope.tenant_id,
      from(i in "incidents", where: i.status != "resolved" and i.app_id in ^scope.ids, select: count())
    )
  end

  @doc "Active outages + rollout signals needing a decision + open anomalies (status tab count)."
  def status_attention_count(scope) do
    data = status(scope)

    length(data.events) + Enum.count(data.gates, &(&1.state in ["hold", "warning"])) +
      Enum.count(data.anomalies, &(&1.state == "open"))
  end

  # -- Incidents -----------------------------------------------------------------------------------------------------

  def incidents(scope) do
    allowed = MapSet.new(scope.ids)

    incidents =
      scope.tenant_id |> ProductIntelligence.list_incidents(scope.actor) |> Enum.filter(&(&1.app_id in allowed))

    known =
      scope.tenant_id |> ProductIntelligence.list_known_issues(scope.actor) |> Enum.filter(&(&1.app_id in allowed))

    {resolved, active} = Enum.split_with(incidents, &(&1.status == "resolved"))
    active_ids = Enum.map(active, & &1.id)
    intel = incident_intel(scope.tenant_id, active_ids)
    decisions = VocManagement.latest_decisions(scope.tenant_id, "incident", active_ids)

    active =
      Enum.sort_by(active, fn i ->
        {if(i.severity == "critical", do: 0, else: 1), -(get_in(intel, [i.id, :confidence_score]) || 0),
         -i.review_count}
      end)

    %{
      active: active,
      resolved: resolved,
      intel: intel,
      decisions: decisions,
      active_known: Enum.reject(known, &(&1.status == "fixed")),
      fixed_known: Enum.filter(known, &(&1.status == "fixed")),
      known_count: length(known),
      packs: if(scope.is_admin and scope.ids != [], do: packs(scope), else: []),
      outages: outages(scope)
    }
  end

  defp incident_intel(_tenant_id, []), do: %{}

  defp incident_intel(tenant_id, ids) do
    tenant_id
    |> Util.all(
      from(x in "incident_intelligence",
        where: x.incident_id in ^ids,
        select: %{
          incident_id: x.incident_id,
          root_cause_hypothesis: x.root_cause_hypothesis,
          confidence_score: x.confidence_score,
          time_to_signal_minutes: x.time_to_signal_minutes,
          regression_of_known_issue_id: x.regression_of_known_issue_id,
          canary_score: x.canary_score,
          suggested_actions_json: x.suggested_actions_json
        }
      )
    )
    |> Map.new(&{&1.incident_id, &1})
  end

  defp packs(scope) do
    Util.all(
      scope.tenant_id,
      from(p in "evidence_packs",
        left_join: a in "apps",
        on: a.id == p.app_id,
        where: is_nil(p.app_id) or p.app_id in ^scope.ids,
        order_by: [desc: p.created_at],
        limit: 50,
        select: %{id: p.id, title: p.title, entity_type: p.entity_type, created_at: p.created_at, app_name: a.name}
      )
    )
  end

  defp outages(%{ids: []}), do: []

  defp outages(scope) do
    Util.all(
      scope.tenant_id,
      from(o in "outage_modes",
        join: a in "apps",
        on: a.id == o.app_id,
        where: o.status == "active" and o.app_id in ^scope.ids,
        order_by: [desc: o.started_at],
        select: %{id: o.id, title: o.title, app_name: a.name}
      )
    )
  end

  # -- Releases ------------------------------------------------------------------------------------------------------

  def releases(scope) do
    allowed = MapSet.new(scope.ids)
    health = ProductIntelligence.release_health(scope.tenant_id, scope.ids)
    revisions = ProductIntelligence.recent_review_revisions(scope.tenant_id, 40, scope.ids)
    canaries = scope.tenant_id |> ReleaseSignals.canary_scores() |> Enum.filter(&(&1.app_id in allowed))
    rank = %{"critical" => 0, "warning" => 1, "stable" => 2}

    alerts =
      health |> Enum.reject(&(&1.signal == "stable")) |> Enum.sort_by(&{rank[&1.signal], -&1.count})

    %{
      health: health,
      alerts: alerts,
      stable: Enum.filter(health, &(&1.signal == "stable")),
      revisions: revisions,
      improved: Enum.count(revisions, &(&1.new_rating > &1.previous_rating)),
      canaries: canaries,
      early_warnings: Enum.filter(canaries, &(&1.canary_score >= 50)),
      evidence: evidence(scope),
      gates_open: scope.tenant_id |> StatusSources.gates(scope.ids) |> Enum.filter(&(&1.state in ["hold", "warning"])),
      app_signals:
        scope.app_rows
        |> Enum.map(fn app ->
          %{
            app: app,
            rows:
              health |> Enum.filter(&(&1.app_id == app.id)) |> Enum.sort_by(& &1.first_seen_at, {:asc, NaiveDateTime})
          }
        end)
        |> Enum.reject(&(&1.rows == []))
    }
  end

  defp evidence(%{ids: []}), do: []

  defp evidence(scope) do
    Util.all(
      scope.tenant_id,
      from(e in "release_evidence",
        join: a in "apps",
        on: a.id == e.app_id,
        where: e.app_id in ^scope.ids,
        order_by: [desc: e.updated_at],
        limit: 30,
        select: %{
          id: e.id,
          app_id: e.app_id,
          version: e.version,
          platform: e.platform,
          evidence_json: e.evidence_json,
          app_name: a.name
        }
      )
    )
  end

  # -- Signals -------------------------------------------------------------------------------------------------------

  def signals(scope) do
    allowed = MapSet.new(scope.ids)

    signals =
      scope.tenant_id
      |> Util.all(
        from(s in "cross_app_signals",
          where: s.status != "resolved",
          order_by: [desc: s.confidence_score, desc: s.updated_at],
          limit: 60,
          select: %{
            id: s.id,
            signal_key: s.signal_key,
            title: s.title,
            summary: s.summary,
            confidence_score: s.confidence_score,
            app_ids_json: s.app_ids_json
          }
        )
      )
      |> Enum.filter(fn row ->
        app_ids = Util.json(row.app_ids_json, [])
        not scope.restricted or (app_ids != [] and Enum.all?(app_ids, &(&1 in allowed)))
      end)

    coverage = scope.tenant_id |> ReleaseSignals.coverage_by_app() |> Enum.filter(&(&1.app_id in allowed))

    %{
      gaps: gaps(scope),
      shifts: shifts(scope),
      phrases: phrases(scope),
      duplicates: duplicates(scope),
      cross_app: Enum.filter(signals, &String.starts_with?(&1.signal_key || "", "label:")),
      watch_hits: Enum.filter(signals, &String.starts_with?(&1.signal_key || "", "watchlist:")),
      watchlist_count:
        Util.one(
          scope.tenant_id,
          from(w in "release_watchlists", where: w.active == true and w.app_id in ^scope.ids, select: count())
        ),
      coverage: coverage,
      coverage_avg:
        if(coverage == [], do: nil, else: round(Enum.sum(Enum.map(coverage, & &1.score)) / length(coverage))),
      competitors: if(scope.restricted, do: [], else: FeedbackHub.competitor_intelligence(scope.tenant_id)),
      paused: if(scope.restricted, do: [], else: FeedbackHub.paused_competitors(scope.tenant_id))
    }
  end

  defp gaps(%{ids: []}), do: []

  defp gaps(scope) do
    Util.all(
      scope.tenant_id,
      from(i in "review_insights",
        join: r in "reviews",
        on: r.id == i.review_id,
        join: a in "apps",
        on: a.id == r.app_id,
        where:
          r.app_id in ^scope.ids and
            (i.churn_risk >= 50 or i.billing_sensitive == true or i.expectation_gap_json != "[]" or
               i.metadata_feedback_json != "[]"),
        order_by: [desc: i.severity_score, desc: r.updated_at],
        limit: 50,
        select: %{
          id: r.id,
          title: r.title,
          rating: r.rating,
          app_name: a.name,
          expectation_gap_json: i.expectation_gap_json,
          metadata_feedback_json: i.metadata_feedback_json,
          churn_risk: i.churn_risk,
          billing_sensitive: i.billing_sensitive,
          severity_score: i.severity_score
        }
      )
    )
  end

  defp shifts(%{ids: []}), do: []

  defp shifts(scope) do
    Util.all(
      scope.tenant_id,
      from(i in "review_insights",
        join: r in "reviews",
        on: r.id == i.review_id,
        join: a in "apps",
        on: a.id == r.app_id,
        where: r.app_id in ^scope.ids and fragment("ABS(COALESCE(?, 0)) >= 0.15", i.sentiment_shift),
        order_by: [desc: fragment("ABS(COALESCE(?, 0))", i.sentiment_shift), desc: r.updated_at],
        limit: 30,
        select: %{
          id: r.id,
          rating: r.rating,
          title: r.title,
          app_name: a.name,
          sentiment_score: i.sentiment_score,
          sentiment_shift: i.sentiment_shift,
          resolution_score: i.resolution_score
        }
      )
    )
  end

  defp phrases(%{ids: []}), do: []

  defp phrases(scope) do
    latest =
      from(x in "phrase_trends",
        where: x.app_id == parent_as(:phrase).app_id,
        select: max(x.period_end)
      )

    Util.all(
      scope.tenant_id,
      from(p in "phrase_trends",
        as: :phrase,
        join: a in "apps",
        on: a.id == p.app_id,
        where: p.app_id in ^scope.ids and p.period_end == subquery(latest),
        order_by: [desc: p.delta, desc: p.count],
        limit: 40,
        select: %{id: p.id, phrase: p.phrase, count: p.count, delta: p.delta, app_name: a.name}
      )
    )
  end

  defp duplicates(%{ids: []}), do: []

  defp duplicates(scope) do
    Util.all(
      scope.tenant_id,
      from(i in "review_insights",
        join: r in "reviews",
        on: r.id == i.review_id,
        join: a in "apps",
        on: a.id == r.app_id,
        where: r.app_id in ^scope.ids and not is_nil(i.duplicate_group_key),
        group_by: i.duplicate_group_key,
        having: count() >= 2,
        order_by: [desc: count()],
        limit: 30,
        select: %{
          duplicate_group_key: i.duplicate_group_key,
          count: count(),
          sample: min(r.body),
          app_name: min(a.name)
        }
      )
    )
  end

  # -- Status --------------------------------------------------------------------------------------------------------

  def status(scope) do
    allowed = MapSet.new(scope.ids)

    %{
      sources: StatusSources.integrations(scope.tenant_id, scope.ids),
      events: StatusSources.active_events(scope.tenant_id, scope.ids),
      anomalies: scope.tenant_id |> AbuseDetection.list(scope.actor) |> Enum.filter(&(&1.app_id in allowed)),
      gates: StatusSources.gates(scope.tenant_id, scope.ids)
    }
  end
end
