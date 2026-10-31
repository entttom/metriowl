defmodule ReviewRelay.Intelligence.SeveritySla do
  @moduledoc """
  Severity triage / SLA (port of `src/lib/severity-triage.ts`). Open reviews with a severity score ≥55 escalate:
  ≥80 → urgent with a 1 h SLA, otherwise high with 4 h; routed to support for billing-sensitive reviews or churn
  risk ≥70, a development route is kept. Never downgrades a higher priority.

  Idempotent: this runs every few minutes, so triage/SLA are only touched when something actually changes (re-running
  used to reset `sla_warned_at`/`sla_breached_at` and re-sent SLA breach notifications forever).
  """

  import Ecto.Query
  alias ReviewRelay.Intelligence.Util

  @closed ~w(published pending_publish ignored no_reply imported)

  @doc "Applies the severity SLA. Returns `%{evaluated, escalated}`."
  def apply(tenant_id) do
    rows =
      Util.all(
        tenant_id,
        from(r in "reviews",
          join: i in "review_insights",
          on: i.review_id == r.id,
          left_join: s in "review_triage_state",
          on: s.review_id == r.id,
          where: r.status not in ^@closed and i.severity_score >= 55,
          select: %{
            id: r.id,
            severity: i.severity_score,
            churn_risk: i.churn_risk,
            billing_sensitive: i.billing_sensitive,
            current_priority: s.priority,
            current_route: s.route
          }
        )
      )

    escalated = Enum.count(rows, &escalate(tenant_id, &1))
    %{evaluated: length(rows), escalated: escalated}
  end

  defp rank("urgent"), do: 3
  defp rank("high"), do: 2
  defp rank("normal"), do: 1
  defp rank(_), do: 0

  defp escalate(tenant_id, row) do
    severity = row.severity || 0
    priority = if severity >= 80, do: "urgent", else: "high"
    churn = row.churn_risk || 0
    route = if row.billing_sensitive || churn >= 70, do: "support", else: row.current_route || "general"
    hours = if severity >= 80, do: 1, else: 4

    if rank(row.current_priority) > rank(priority) do
      false
    else
      now = Util.now()
      due = DateTime.add(now, hours * 3600, :second)
      next_route = if row.current_route == "development", do: row.current_route, else: route
      triage_changed = row.current_priority != priority or row.current_route != next_route

      if triage_changed, do: upsert_state(tenant_id, row.id, priority, route, now)

      sla_changed =
        Util.update_all(
          tenant_id,
          from(r in "reviews",
            where:
              r.id == ^row.id and
                (is_nil(r.sla_due_at) or r.sla_due_at > type(^due, :utc_datetime_usec))
          ),
          sla_due_at: due,
          sla_warned_at: nil,
          sla_breached_at: nil,
          updated_at: now
        ) > 0

      if triage_changed or sla_changed do
        Util.audit(tenant_id, "review.severity_escalated",
          entity_type: "review",
          entity_id: row.id,
          actor: "worker",
          detail: %{
            severity: severity,
            priority: priority,
            route: route,
            slaHours: hours,
            churnRisk: row.churn_risk,
            billingSensitive: row.billing_sensitive == true
          }
        )

        true
      else
        false
      end
    end
  end

  # INSERT … ON CONFLICT DO UPDATE without touching rule_id; a development route is kept.
  defp upsert_state(tenant_id, review_id, priority, route, now) do
    conflict =
      from(s in "review_triage_state",
        update: [
          set: [
            priority: ^priority,
            route: fragment("CASE WHEN ? = 'development' THEN ? ELSE ? END", s.route, s.route, ^route),
            applied_at: ^now,
            updated_at: ^now
          ]
        ]
      )

    ReviewRelay.Repo.insert_all(
      "review_triage_state",
      [%{review_id: review_id, rule_id: nil, priority: priority, route: route, applied_at: now, updated_at: now}],
      prefix: Util.prefix(tenant_id),
      on_conflict: conflict,
      conflict_target: [:review_id]
    )
  end
end
