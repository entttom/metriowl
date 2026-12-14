defmodule MetriOwl.Insights.Governance do
  @moduledoc """
  Hourly governance pass (port of `src/lib/v7-governance.ts` without the collaboration notifications, which belong to
  the Notifications area): adaptive incident state, pre-release risk, contradictory official replies, response style
  analysis and delivery of executive briefs / board packs.
  """

  import MetriOwl.Insights.SQL, only: [rows: 1, one: 1, scalar: 1, column: 1, num: 1, clamp: 1, js_round: 1]

  alias MetriOwl.Insights.{Predictive, Recipients, SQL}
  alias MetriOwl.Repo

  @doc """
  Detected incidents open/monitor by the adaptive threshold. A human (or GitHub/promotion) status decision wins, and
  automatic flips are limited to one per 24 hours. The threshold is appended to the suggested actions.
  """
  def apply_adaptive_incident_governance(tenant_id) do
    SQL.run(tenant_id, fn ->
      incidents =
        rows(
          Repo.query!(
            "SELECT i.id,i.app_id,i.status,i.review_count FROM incidents i WHERE i.status!='resolved' AND EXISTS(SELECT 1 FROM audit_logs a WHERE a.entity_type='incident' AND a.entity_id=i.id AND a.event='incident.detected')",
            []
          )
        )

      {changed, _} =
        Enum.reduce(incidents, {0, %{}}, fn i, {changed, thresholds} ->
          thresholds =
            Map.put_new_lazy(thresholds, i["app_id"], fn ->
              Predictive.adaptive_incident_threshold(tenant_id, i["app_id"]).threshold
            end)

          threshold = Map.fetch!(thresholds, i["app_id"])
          {changed + govern(tenant_id, i, threshold), thresholds}
        end)

      %{evaluated: length(incidents), changed: changed}
    end)
  end

  defp govern(tenant_id, i, threshold) do
    next = if num(i["review_count"]) >= threshold, do: "open", else: "monitoring"

    manual =
      scalar(
        Repo.query!(
          "SELECT 1 FROM audit_logs WHERE entity_type='incident' AND entity_id=$1 AND (event IN ('incident.promoted_to_known_issue','incident.github_state_changed') OR (event='incident.status_changed' AND COALESCE(actor,'') NOT IN ('system','worker'))) LIMIT 1",
          [i["id"]]
        )
      )

    recent_auto =
      scalar(
        Repo.query!(
          "SELECT MAX(created_at) FROM audit_logs WHERE entity_type='incident' AND entity_id=$1 AND event='incident.adaptive_threshold_state'",
          [i["id"]]
        )
      )

    rate_limited = recent_auto != nil and SQL.ms(SQL.now()) - SQL.ms(recent_auto) < SQL.day_ms()

    changed =
      if i["status"] != next and is_nil(manual) and not rate_limited do
        Repo.query!("UPDATE incidents SET status=$1,updated_at=$2 WHERE id=$3", [next, SQL.now(), i["id"]])

        MetriOwl.Audit.log(tenant_id, "incident.adaptive_threshold_state",
          entity_type: "incident",
          entity_id: i["id"],
          actor: "worker",
          detail: %{reviewCount: i["review_count"], threshold: threshold, from: i["status"], to: next}
        )

        1
      else
        0
      end

    case one(Repo.query!("SELECT suggested_actions_json FROM incident_intelligence WHERE incident_id=$1", [i["id"]])) do
      nil ->
        :ok

      intel ->
        actions =
          intel["suggested_actions_json"]
          |> SQL.decode([])
          |> List.wrap()
          |> Enum.reject(&Regex.match?(~r/^Adaptiver Schwellenwert: /u, to_string(&1)))
          |> Kernel.++(["Adaptiver Schwellenwert: #{threshold} Reviews in 7 Tagen"])
          |> Enum.uniq()

        Repo.query!("UPDATE incident_intelligence SET suggested_actions_json=$1,updated_at=$2 WHERE incident_id=$3", [
          Jason.encode!(actions),
          SQL.now(),
          i["id"]
        ])
    end

    changed
  end

  @doc "Risk of releases with release notes but no reviews yet (pre-release)."
  def calculate_pre_release_risk(tenant_id) do
    SQL.run(tenant_id, fn ->
      releases =
        rows(
          Repo.query!(
            "SELECT n.app_id,n.version,n.platform,string_agg(n.notes,' | ') notes,MAX(COALESCE(n.released_at,n.synced_at)) release_at FROM release_notes n GROUP BY n.app_id,n.version,n.platform",
            []
          )
        )

      updated = Enum.count(releases, &pre_release_risk(tenant_id, &1))
      %{updated: updated}
    end)
  end

  defp pre_release_risk(tenant_id, r) do
    review_count =
      num(
        scalar(
          Repo.query!("SELECT COUNT(*) FROM reviews WHERE app_id=$1 AND app_version=$2", [r["app_id"], r["version"]])
        )
      )

    if review_count > 0 do
      false
    else
      known =
        num(scalar(Repo.query!("SELECT COUNT(*) FROM known_issues WHERE app_id=$1 AND status!='fixed'", [r["app_id"]])))

      watch =
        num(
          scalar(
            Repo.query!(
              "SELECT COUNT(*) FROM release_watchlists WHERE app_id=$1 AND active AND (version IS NULL OR version=$2)",
              [r["app_id"], r["version"]]
            )
          )
        )

      debt = Predictive.product_debt_score(tenant_id, r["app_id"]).score
      health_row = scalar(Repo.query!("SELECT score FROM app_health_scores WHERE app_id=$1", [r["app_id"]]))
      health = if is_nil(health_row), do: 100, else: num(health_row)
      notes = String.downcase(r["notes"] || "")

      risky =
        ~r/migration|rewrite|major|breaking|database|auth|login|payment|subscription|sync|new architecture|umstellung|migration|neu implementiert/u
        |> Regex.scan(notes)
        |> length()

      components = %{
        reviewCount: 0,
        openKnownIssues: known,
        watchlistTopics: watch,
        productDebt: debt,
        previousHealth: health,
        releaseNoteRiskTerms: risky,
        preRelease: true
      }

      risk = clamp(js_round(known * 8 + watch * 12 + debt * 0.25 + (100 - health) * 0.2 + risky * 7))
      platform = if r["platform"] in [nil, ""], do: nil, else: r["platform"]
      Predictive.upsert_release_risk_score(tenant_id, r["app_id"], r["version"], platform, risk, components)
      true
    end
  end

  @doc "Official replies that say a capability is and is not supported get a contradiction audit entry."
  def detect_official_response_contradictions(tenant_id) do
    SQL.run(tenant_id, fn ->
      conflicts =
        Repo.query!("SELECT id FROM apps", [])
        |> column()
        |> Enum.reduce(0, fn app_id, conflicts -> conflicts + app_contradictions(app_id) end)

      %{conflicts: conflicts}
    end)
  end

  defp app_contradictions(app_id) do
    meta =
      one(
        Repo.query!(
          "SELECT expected_capabilities,unsupported_capabilities FROM app_metadata_expectations WHERE app_id=$1",
          [
            app_id
          ]
        )
      ) || %{}

    terms =
      "#{meta["expected_capabilities"] || ""}\n#{meta["unsupported_capabilities"] || ""}"
      |> String.split(~r/[\n,;]/)
      |> Enum.map(&(&1 |> String.trim() |> String.downcase()))
      |> Enum.filter(&(String.length(&1) >= 3))
      |> Enum.uniq()
      |> Enum.take(40)

    if terms == [] do
      0
    else
      responses =
        Repo.query!(
          "SELECT id,published_response_body FROM reviews WHERE app_id=$1 AND published_response_body IS NOT NULL",
          [
            app_id
          ]
        )
        |> rows()
        |> Enum.map(fn r ->
          body = String.downcase(r["published_response_body"] || "")
          %{id: r["id"], body: body, kind: classify(body)}
        end)

      Enum.count(terms, fn term ->
        matching = Enum.filter(responses, &String.contains?(&1.body, term))
        pos = Enum.filter(matching, &(&1.kind == :pos))
        neg = Enum.filter(matching, &(&1.kind == :neg))

        if pos != [] and neg != [] do
          message =
            "Offizielle Antworten enthalten widersprüchliche Aussagen zu „#{term}“ (#{length(pos)} positiv / #{length(neg)} negativ)."

          Enum.each(pos ++ neg, &merge_audit(&1.id, 75, message))
          true
        else
          false
        end
      end)
    end
  end

  defp classify(body) do
    cond do
      Regex.match?(
        ~r/\b(not supported|does not support|doesn't support|not available|nicht unterstützt|nicht verfügbar|kein support|funktioniert nicht)\b/iu,
        body
      ) ->
        :neg

      Regex.match?(
        ~r/\b(supports?|supported|available|works|unterstützt|verfügbar|funktioniert|kann genutzt|können sie)\b/iu,
        body
      ) ->
        :pos

      true ->
        nil
    end
  end

  # Unchanged findings are not rewritten.
  defp merge_audit(review_id, score, message) do
    row =
      one(
        Repo.query!("SELECT contradiction_score,stale_score,issues_json FROM response_audits WHERE review_id=$1", [
          review_id
        ])
      )

    previous = if row, do: List.wrap(SQL.decode(row["issues_json"], [])), else: []

    unless row && message in previous && num(row["contradiction_score"]) >= score do
      issues = Enum.uniq(previous ++ [message])

      Repo.query!(
        "INSERT INTO response_audits (review_id,contradiction_score,stale_score,issues_json,checked_at) VALUES ($1,$2,$3,$4,$5) ON CONFLICT (review_id) DO UPDATE SET contradiction_score=GREATEST(response_audits.contradiction_score,excluded.contradiction_score),issues_json=excluded.issues_json,checked_at=excluded.checked_at",
        [
          review_id,
          max(num(row && row["contradiction_score"]), score),
          num(row && row["stale_score"]),
          Jason.encode!(issues),
          SQL.now()
        ]
      )
    end
  end

  @doc "Rating change after replies grouped by reply style (concise/detailed, apology, support redirect)."
  def response_style_analysis(tenant_id, app_id \\ nil) do
    SQL.run(tenant_id, fn ->
      Repo.query!(
        "SELECT r.id,r.app_id,r.published_response_body,rr.previous_rating,rr.new_rating FROM reviews r LEFT JOIN review_revisions rr ON rr.review_id=r.id AND rr.id=(SELECT id FROM review_revisions x WHERE x.review_id=r.id ORDER BY x.detected_at DESC LIMIT 1) WHERE r.published_response_body IS NOT NULL AND ($1::text IS NULL OR r.app_id=$1)",
        [app_id]
      )
      |> rows()
      |> Enum.group_by(fn r ->
        b = String.downcase(r["published_response_body"] || "")

        [
          if(String.length(b) < 260, do: "concise", else: "detailed"),
          if(Regex.match?(~r/(sorry|entschuld|bedauer)/u, b), do: "apology", else: "neutral"),
          if(Regex.match?(~r/(support|kontakt|email|ticket)/u, b), do: "support_redirect", else: "self_contained")
        ]
        |> Enum.join("+")
      end)
      |> Enum.map(fn {style, list} ->
        deltas =
          Enum.map(list, fn r ->
            if is_nil(r["new_rating"]) or is_nil(r["previous_rating"]),
              do: 0,
              else: num(r["new_rating"]) - num(r["previous_rating"])
          end)

        %{
          style: style,
          count: length(list),
          average_delta: Enum.sum(deltas) / max(1, length(list)),
          improved_share: Enum.count(deltas, &(&1 > 0)) / max(1, length(list))
        }
      end)
      |> Enum.sort_by(& &1.average_delta, :desc)
    end)
  end

  @brief_app_limit 15
  @brief_repeat_days 7

  @doc """
  Today's executive briefs go out once (`executive_brief.delivered` per brief) as one combined notification per
  user: one line per accessible app, apps without anything notable are left out. A user with nothing notable gets no
  notification at all. A brief that says the same as one delivered for the app in the last #{@brief_repeat_days} days
  (same summary lines, same unanswered questions) is not delivered again, so an unchanged state is announced at most
  once a week.
  """
  def deliver_executive_briefs(tenant_id) do
    SQL.run(tenant_id, fn ->
      pending =
        Repo.query!(
          "SELECT b.id,b.app_id,b.body_json,a.name app_name FROM executive_briefs b JOIN apps a ON a.id=b.app_id WHERE b.brief_date=$1 ORDER BY a.name,b.id",
          [SQL.day_key(SQL.now())]
        )
        |> rows()
        |> Enum.map(&Map.put(&1, "summary", brief_summary(&1)))
        |> Enum.reject(
          &(&1["summary"] == [] or delivered?("executive_brief.delivered", &1["id"]) or repeated_brief?(&1))
        )

      recipients = notify_brief_recipients(tenant_id, pending)

      Enum.each(pending, fn b ->
        MetriOwl.Audit.log(tenant_id, "executive_brief.delivered",
          entity_type: "executive_brief",
          entity_id: b["id"],
          actor: "worker",
          detail: %{appId: b["app_id"]}
        )
      end)

      %{delivered: length(pending), recipients: recipients}
    end)
  end

  # True when a brief of the app delivered in the last `@brief_repeat_days` days said the same.
  defp repeated_brief?(b) do
    today = Date.utc_today()
    from = today |> Date.add(-(@brief_repeat_days - 1)) |> Date.to_iso8601()
    fingerprint = brief_fingerprint(b["body_json"])

    Repo.query!(
      "SELECT b.body_json FROM executive_briefs b WHERE b.app_id=$1 AND b.brief_date>=$2 AND b.brief_date<$3 AND " <>
        "EXISTS (SELECT 1 FROM audit_logs l WHERE l.event='executive_brief.delivered' AND l.entity_id=b.id)",
      [b["app_id"], from, Date.to_iso8601(today)]
    )
    |> rows()
    |> Enum.any?(&(brief_fingerprint(&1["body_json"]) == fingerprint))
  end

  defp brief_fingerprint(body_json) do
    body = SQL.decode(body_json, %{})

    questions =
      case body["unansweredQuestions"] do
        list when is_list(list) -> list |> Enum.map(&(is_map(&1) && &1["id"])) |> Enum.sort()
        _ -> []
      end

    {List.wrap(body["summary"]), questions}
  end

  defp brief_summary(b) do
    case SQL.decode(b["body_json"], %{})["summary"] do
      summary when is_list(summary) -> Enum.filter(summary, &(is_binary(&1) and &1 != ""))
      _ -> []
    end
  end

  # One `report` notification per user with the briefs of the apps that user may access (in app name order), muted
  # apps left out (`Notifications.Bundle`). The stored summary is German (canonical form); English users get it
  # localised like on the pages (`MetriOwlWeb.IntelI18n`).
  defp notify_brief_recipients(_tenant_id, []), do: 0

  defp notify_brief_recipients(tenant_id, briefs) do
    MetriOwl.Notifications.Bundle.notify(tenant_id, Enum.map(briefs, &brief_item/1),
      type: "report",
      report_kind: "brief",
      group_key: "report:brief:#{SQL.day_key(SQL.now())}",
      recipients: &Recipients.users_for_app(tenant_id, &1),
      title: fn _items, _locale -> "Daily Executive Brief" end,
      line: fn item, locale ->
        "#{item.app_name}: #{Enum.map_join(item.summary, " · ", &MetriOwlWeb.IntelI18n.text(&1, locale))}"
      end,
      limit: @brief_app_limit
    )
  end

  defp brief_item(b), do: %{app_id: b["app_id"], app_name: b["app_name"], summary: b["summary"]}

  defp delivered?(event, id) do
    scalar(Repo.query!("SELECT 1 FROM audit_logs WHERE event=$1 AND entity_id=$2 LIMIT 1", [event, id])) != nil
  end

  @doc "The hourly governance pass (`runV7Governance`)."
  def run(tenant_id) do
    %{
      adaptive: apply_adaptive_incident_governance(tenant_id),
      pre_release_risk: calculate_pre_release_risk(tenant_id),
      contradictions: detect_official_response_contradictions(tenant_id),
      brief_delivery: deliver_executive_briefs(tenant_id)
    }
  end
end
