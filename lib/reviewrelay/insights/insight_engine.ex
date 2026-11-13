defmodule ReviewRelay.Insights.InsightEngine do
  @moduledoc """
  Hourly insight reports (port of `src/lib/insight-engine.ts`): feature demand scores, fix verification of known
  issues, management summaries, weekly VoC reports, the workspace-wide team quality report and 7-day release
  retrospectives, followed by the knowledge graph sync and the predictive pass. Reports are write-once per key; the
  NULL app id of workspace-wide reports is compared NULL-safely so reruns never duplicate them.
  """

  import ReviewRelay.Insights.SQL, only: [rows: 1, one: 1, scalar: 1, column: 1, num: 1, avg: 1]

  alias ReviewRelay.Insights.{KnowledgeGraph, Predictive, Recipients, SQL}
  alias ReviewRelay.Repo

  defp start_of_week do
    today = Date.utc_today()
    weekday = Date.day_of_week(today) - 1
    NaiveDateTime.new!(Date.add(today, -weekday), ~T[00:00:00.000])
  end

  # ------------------------------------------------------------------ feature demand

  @doc "Demand and growth score of every feature request that is not shipped."
  def recalculate_feature_demand_scores(tenant_id) do
    SQL.run(tenant_id, fn ->
      ids = column(Repo.query!("SELECT id FROM feature_requests WHERE status!='shipped'", []))
      recent_cut = SQL.ms(SQL.days_ago(14))
      prev_cut = SQL.ms(SQL.days_ago(28))
      Enum.each(ids, &feature_demand(&1, recent_cut, prev_cut))
      %{updated: length(ids)}
    end)
  end

  defp feature_demand(id, recent_cut, prev_cut) do
    reviews =
      Repo.query!(
        "SELECT r.territory,r.app_version,COALESCE(r.apple_created_at,r.created_at) created_at FROM feature_request_reviews x JOIN reviews r ON r.id=x.review_id WHERE x.feature_request_id=$1",
        [id]
      )
      |> rows()
      |> Enum.map(&Map.put(&1, "t", SQL.ms(&1["created_at"])))

    count = length(reviews)
    recent = Enum.count(reviews, &(&1["t"] >= recent_cut))
    previous = Enum.count(reviews, &(&1["t"] >= prev_cut and &1["t"] < recent_cut))
    territories = reviews |> Enum.map(& &1["territory"]) |> Enum.reject(&(&1 in [nil, ""])) |> Enum.uniq() |> length()
    versions = reviews |> Enum.map(& &1["app_version"]) |> Enum.reject(&(&1 in [nil, ""])) |> Enum.uniq() |> length()

    growth =
      cond do
        previous > 0 -> (recent - previous) / previous
        recent > 0 -> 1
        true -> 0
      end

    volume = min(45, :math.log2(count + 1) * 12)
    recency = if count > 0, do: min(20, recent / count * 30), else: 0
    growth_part = (growth + 0.25) |> Kernel.*(16) |> min(20) |> max(0)
    diversity = min(15, territories * 2 + versions * 2.5)
    score = (volume + recency + growth_part + diversity) |> min(100) |> max(0)

    Repo.query!(
      "UPDATE feature_requests SET demand_score=$1,growth_score=$2,unique_territories=$3,unique_versions=$4,last_scored_at=$5 WHERE id=$6",
      [score / 1, growth / 1, territories, versions, SQL.now(), id]
    )
  end

  # ------------------------------------------------------------------ fix verification

  @doc "Known issues marked fixed: regression (≥3 matching 1–3★ reviews), verified (7 days quiet) or monitoring."
  def verify_known_issue_fixes(tenant_id) do
    SQL.run(tenant_id, fn ->
      issues =
        rows(
          Repo.query!(
            "SELECT id,app_id,title,resolved_at,verification_status,recurrence_count FROM known_issues WHERE status='fixed'",
            []
          )
        )

      result =
        Enum.reduce(issues, %{checked: 0, regressions: 0, verified: 0}, fn issue, acc ->
          if issue["resolved_at"], do: verify_fix(tenant_id, issue, acc), else: acc
        end)

      result
    end)
  end

  defp verify_fix(tenant_id, issue, acc) do
    label_ids =
      column(
        Repo.query!("SELECT DISTINCT label_id FROM incidents WHERE known_issue_id=$1 AND label_id IS NOT NULL", [
          issue["id"]
        ])
      )

    count =
      if label_ids == [] do
        0
      else
        num(
          scalar(
            Repo.query!(
              "SELECT COUNT(*) FROM reviews r WHERE r.app_id=$1 AND COALESCE(r.apple_created_at,r.created_at)>$2 AND r.rating<=3 AND EXISTS(SELECT 1 FROM review_label_assignments a WHERE a.review_id=r.id AND a.label_id=ANY($3))",
              [issue["app_id"], issue["resolved_at"], label_ids]
            )
          )
        )
      end

    age_days = (SQL.ms(SQL.now()) - SQL.ms(issue["resolved_at"])) / SQL.day_ms()

    next =
      cond do
        count >= 3 -> "regression"
        age_days >= 7 and count == 0 -> "verified"
        true -> "monitoring"
      end

    transitioned = next != issue["verification_status"]

    recurrence =
      num(issue["recurrence_count"]) +
        if(next == "regression" and issue["verification_status"] != "regression", do: 1, else: 0)

    at = SQL.now()

    Repo.query!(
      "UPDATE known_issues SET verification_status=$1,verification_checked_at=$2,recurrence_count=$3,updated_at=$2 WHERE id=$4",
      [next, at, recurrence, issue["id"]]
    )

    if next == "regression" and transitioned do
      Recipients.notify_app_users(
        tenant_id,
        issue["app_id"],
        "escalation",
        "Fix möglicherweise unvollständig: #{issue["title"]}",
        "Nach dem als behoben markierten Problem wurden #{count} neue passende 1–3★-Reviews erkannt."
      )

      ReviewRelay.Audit.log(tenant_id, "known_issue.fix_regression_detected",
        entity_type: "known_issue",
        entity_id: issue["id"],
        actor: "worker",
        detail: %{matchingReviews: count, recurrence: recurrence}
      )
    end

    %{
      acc
      | checked: acc.checked + 1,
        regressions: acc.regressions + if(next == "regression", do: 1, else: 0),
        verified: acc.verified + if(next == "verified", do: 1, else: 0)
    }
  end

  # ------------------------------------------------------------------ reports

  defp report_exists?(type, key, app_id) do
    scalar(
      Repo.query!(
        "SELECT 1 FROM insight_reports WHERE type=$1 AND report_key=$2 AND app_id IS NOT DISTINCT FROM $3",
        [type, key, app_id]
      )
    ) != nil
  end

  # insight_reports_unique(type,report_key,app_id) treats NULL app ids as distinct: check NULL-safely first.
  defp insert_report(input) do
    if report_exists?(input.type, input.key, input[:app_id]) do
      false
    else
      result =
        Repo.query!(
          "INSERT INTO insight_reports (id,app_id,type,report_key,period_start,period_end,title,body_json,created_at) VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9) ON CONFLICT DO NOTHING",
          [
            Ash.UUID.generate(),
            input[:app_id],
            input.type,
            input.key,
            input[:start],
            input[:end],
            input.title,
            SQL.encode(input.body),
            SQL.now()
          ]
        )

      SQL.affected(result) == 1
    end
  end

  defp rating_stats(app_id, start, stop) do
    ratings =
      column(
        Repo.query!(
          "SELECT rating FROM reviews WHERE app_id=$1 AND COALESCE(apple_created_at,created_at)>=$2 AND ($3::timestamp IS NULL OR COALESCE(apple_created_at,created_at)<$3)",
          [app_id, start, stop]
        )
      )

    count = length(ratings)
    %{count: count, average: avg(ratings), low: if(count > 0, do: Enum.count(ratings, &(&1 <= 2)) / count, else: 0)}
  end

  defp enabled_apps, do: rows(Repo.query!("SELECT id,name FROM apps WHERE enabled", []))

  @doc "Daily management summary per enabled app."
  def generate_management_summaries(tenant_id) do
    SQL.run(tenant_id, fn ->
      today = SQL.day_key(SQL.now())
      since = SQL.days_ago(7)
      previous = SQL.days_ago(14)

      created =
        Enum.count(enabled_apps(), fn app ->
          key = "#{app["id"]}:#{today}"

          if report_exists?("management_summary", key, app["id"]) do
            false
          else
            current = rating_stats(app["id"], since, nil)
            prior = rating_stats(app["id"], previous, since)

            body = %{
              reviews7d: current,
              previous7d: prior,
              ratingDelta: current.average - prior.average,
              activeIncidents:
                rows(
                  Repo.query!(
                    "SELECT title,severity,review_count FROM incidents WHERE app_id=$1 AND status!='resolved' ORDER BY severity DESC,review_count DESC LIMIT 5",
                    [app["id"]]
                  )
                ),
              topFeatureRequests:
                rows(
                  Repo.query!(
                    "SELECT title,demand_score,growth_score,review_count FROM feature_requests WHERE app_id=$1 AND status!='shipped' ORDER BY demand_score DESC LIMIT 5",
                    [app["id"]]
                  )
                ),
              fixRegressions:
                rows(
                  Repo.query!(
                    "SELECT title,recurrence_count FROM known_issues WHERE app_id=$1 AND verification_status='regression'",
                    [app["id"]]
                  )
                ),
              pendingFollowupCampaigns:
                num(
                  scalar(
                    Repo.query!(
                      "SELECT COUNT(*) FROM followup_campaigns WHERE app_id=$1 AND status IN ('pending','running','ready','partial')",
                      [app["id"]]
                    )
                  )
                )
            }

            insert_report(%{
              app_id: app["id"],
              type: "management_summary",
              key: key,
              start: SQL.js_iso(since),
              end: SQL.js_iso(SQL.now()),
              title: "#{app["name"]} · Management Summary #{today}",
              body: body
            })
          end
        end)

      %{created: created}
    end)
  end

  @doc "Weekly Voice-of-Customer report per enabled app for the previous ISO week (announced by `announce_weekly_reports/2`)."
  def generate_weekly_voc_reports(tenant_id) do
    SQL.run(tenant_id, fn ->
      stop = start_of_week()
      start = NaiveDateTime.add(stop, -7, :day)
      start_day = SQL.day_key(start)

      created =
        Enum.count(enabled_apps(), fn app ->
          key = "#{app["id"]}:#{start_day}"

          if report_exists?("weekly_voc", key, app["id"]) do
            false
          else
            weekly_report(app, key, start, stop)
          end
        end)

      %{created: created}
    end)
  end

  defp weekly_report(app, key, start, stop) do
    stats = rating_stats(app["id"], start, stop)

    features =
      rows(
        Repo.query!(
          "SELECT title,demand_score,review_count,growth_score FROM feature_requests WHERE app_id=$1 ORDER BY demand_score DESC LIMIT 10",
          [app["id"]]
        )
      )

    body = %{
      period: %{start: SQL.js_iso(start), end: SQL.js_iso(stop)},
      ratings: stats,
      topTopics:
        rows(
          Repo.query!(
            "SELECT l.name,COUNT(*) count FROM review_label_assignments a JOIN review_labels l ON l.id=a.label_id JOIN reviews r ON r.id=a.review_id WHERE r.app_id=$1 AND COALESCE(r.apple_created_at,r.created_at)>=$2 AND COALESCE(r.apple_created_at,r.created_at)<$3 GROUP BY l.id,l.name ORDER BY count DESC LIMIT 10",
            [app["id"], start, stop]
          )
        ),
      featureRequests: features,
      incidents:
        rows(
          Repo.query!(
            "SELECT title,severity,status,review_count FROM incidents WHERE app_id=$1 AND updated_at>=$2 ORDER BY updated_at DESC LIMIT 10",
            [app["id"], start]
          )
        ),
      ratingChanges:
        one(
          Repo.query!(
            "SELECT COUNT(*) changed,COUNT(*) FILTER (WHERE rr.new_rating>rr.previous_rating) improved FROM review_revisions rr JOIN reviews r ON r.id=rr.review_id WHERE r.app_id=$1 AND rr.detected_at>=$2 AND rr.detected_at<$3",
            [app["id"], start, stop]
          )
        )
    }

    insert_report(%{
      app_id: app["id"],
      type: "weekly_voc",
      key: key,
      start: SQL.js_iso(start),
      end: SQL.js_iso(stop),
      title: "#{app["name"]} · Voice of Customer",
      body: body
    })
  end

  @doc """
  Announces last week's Voice-of-Customer reports: one `report` notification per user (`Notifications.Bundle`) from
  the user's digest hour on, listing only apps with activity (reviews, rating changes or incidents), most notable
  first. A user whose apps had no activity gets nothing. Once per user and week (`report:weekly:<monday>`).
  Returns `%{notified: n}`.
  """
  def announce_weekly_reports(tenant_id, now \\ DateTime.utc_now()) do
    SQL.run(tenant_id, fn ->
      start_day = start_of_week() |> NaiveDateTime.add(-7, :day) |> SQL.day_key()

      items =
        Repo.query!(
          "SELECT r.app_id,r.body_json,a.name app_name FROM insight_reports r JOIN apps a ON a.id=r.app_id WHERE r.type='weekly_voc' AND r.report_key=r.app_id || ':' || $1 AND a.enabled",
          [start_day]
        )
        |> rows()
        |> Enum.map(&weekly_item/1)
        |> Enum.filter(&weekly_activity?/1)
        |> Enum.sort_by(&{-&1.incidents, -&1.low, -&1.count, &1.app_name})

      notified =
        ReviewRelay.Notifications.Bundle.notify(tenant_id, items,
          type: "report",
          report_kind: "weekly",
          group_key: "report:weekly:#{start_day}",
          recipients: &Recipients.users_for_app(tenant_id, &1),
          title: &weekly_title(&1, &2, start_day),
          line: &weekly_line/2,
          link: "/analytics?tab=reports",
          due?: true,
          now: now
        )

      %{notified: notified}
    end)
  end

  defp weekly_item(row) do
    body = SQL.decode(row["body_json"], %{})
    ratings = body["ratings"] || %{}
    changes = body["ratingChanges"] || %{}

    %{
      app_id: row["app_id"],
      app_name: row["app_name"],
      count: num(ratings["count"]),
      average: num(ratings["average"]),
      low: num(ratings["low"]),
      incidents: length(List.wrap(body["incidents"])),
      changed: num(changes["changed"])
    }
  end

  defp weekly_activity?(item), do: item.count > 0 or item.incidents > 0 or item.changed > 0

  defp weekly_title(items, locale, start_day) do
    week = start_day |> Date.from_iso8601!() |> Date.to_erl() |> :calendar.iso_week_number() |> elem(1)

    case {locale, length(items)} do
      {"en", 1} -> "Weekly report CW #{week} · 1 app with activity"
      {"en", n} -> "Weekly report CW #{week} · #{n} apps with activity"
      {_, 1} -> "Wochenbericht KW #{week} · 1 App mit Aktivität"
      {_, n} -> "Wochenbericht KW #{week} · #{n} Apps mit Aktivität"
    end
  end

  defp weekly_line(item, locale) do
    average = :erlang.float_to_binary(item.average / 1, decimals: 2)
    average = if locale == "en", do: average, else: String.replace(average, ".", ",")

    parts =
      [
        count_text(item.count, locale, {"Review", "Reviews"}, {"review", "reviews"}),
        item.count > 0 && "Ø #{average}★",
        item.incidents > 0 && count_text(item.incidents, locale, {"Incident", "Incidents"}, {"incident", "incidents"}),
        item.changed > 0 &&
          count_text(
            item.changed,
            locale,
            {"Bewertungsänderung", "Bewertungsänderungen"},
            {"rating change", "rating changes"}
          )
      ]
      |> Enum.filter(& &1)

    "#{item.app_name}: #{Enum.join(parts, " · ")}"
  end

  defp count_text(1, "en", _de, {one, _many}), do: "1 #{one}"
  defp count_text(n, "en", _de, {_one, many}), do: "#{n} #{many}"
  defp count_text(1, _locale, {one, _many}, _en), do: "1 #{one}"
  defp count_text(n, _locale, {_one, many}, _en), do: "#{n} #{many}"

  @doc "Workspace-wide team quality report for the previous week (process metrics, not a ranking)."
  def generate_team_quality_reports(tenant_id) do
    SQL.run(tenant_id, fn ->
      stop = start_of_week()
      start = NaiveDateTime.add(stop, -7, :day)
      key = SQL.day_key(start)

      if report_exists?("team_quality", key, nil) do
        %{created: 0}
      else
        users =
          Repo.query!(
            """
            SELECT u.id user_id,u.display_name,
              COUNT(a.id) FILTER (WHERE a.event IN ('review.web_published','review.submitted')) published,
              COUNT(a.id) FILTER (WHERE a.event='review.quality_gate_overridden') overrides,
              COUNT(a.id) FILTER (WHERE a.event IN ('review.web_ai_draft_created','review.draft_created')) ai_drafts,
              COUNT(a.id) FILTER (WHERE a.event IN ('review.web_manual_draft_created','review.manual_draft_created')) manual_drafts
            FROM users u LEFT JOIN audit_logs a ON a.user_id=u.id AND a.created_at>=$1 AND a.created_at<$2
            GROUP BY u.id,u.display_name ORDER BY published DESC
            """,
            [start, stop]
          )
          |> rows()
          |> Enum.map(fn u ->
            %{
              userId: u["user_id"],
              displayName: u["display_name"],
              published: u["published"],
              overrides: u["overrides"],
              aiDrafts: u["ai_drafts"],
              manualDrafts: u["manual_drafts"]
            }
          end)

        created =
          insert_report(%{
            type: "team_quality",
            key: key,
            start: SQL.js_iso(start),
            end: SQL.js_iso(stop),
            title: "Team Quality",
            body: %{
              period: %{start: SQL.js_iso(start), end: SQL.js_iso(stop)},
              users: users,
              note: "Process metrics, not an employee ranking."
            }
          })

        %{created: if(created, do: 1, else: 0)}
      end
    end)
  end

  @doc "7-day retrospective of every version with ≥3 reviews whose first review is at least 7 days old."
  def generate_release_postmortems(tenant_id) do
    SQL.run(tenant_id, fn ->
      apps = Repo.query!("SELECT id,name FROM apps", []) |> rows() |> Map.new(&{&1["id"], &1["name"]})

      # releaseHealth belongs to Intelligence (product-intelligence.ts).
      created =
        tenant_id
        |> ReviewRelay.Intelligence.ProductIntelligence.release_health()
        |> Enum.count(fn row ->
          key = "#{row.app_id}:#{row.platform || "unknown"}:#{row.version}:7d"

          if row.count < 3 or report_exists?("release_postmortem", key, row.app_id) do
            false
          else
            postmortem(row, key, Map.get(apps, row.app_id))
          end
        end)

      %{created: created}
    end)
  end

  defp postmortem(_row, _key, nil), do: false

  defp postmortem(row, key, app_name) do
    first =
      scalar(
        Repo.query!(
          "SELECT MIN(COALESCE(apple_created_at,created_at)) FROM reviews WHERE app_id=$1 AND app_version=$2 AND ($3::text IS NULL OR platform=$3)",
          [row.app_id, row.version, row.platform]
        )
      )

    if is_nil(first) or SQL.ms(SQL.now()) - SQL.ms(first) < 7 * SQL.day_ms() do
      false
    else
      body = %{
        version: row.version,
        platform: row.platform,
        count: row.count,
        averageRating: row.average_rating,
        lowRatingShare: row.low_rating_share,
        previousVersion: row.previous_version,
        averageDelta: row.average_delta,
        lowRatingShareDelta: row.low_rating_share_delta,
        signal: row.signal,
        releaseNotes:
          rows(
            Repo.query!("SELECT locale,notes,source FROM release_notes WHERE app_id=$1 AND version=$2", [
              row.app_id,
              row.version
            ])
          ),
        incidents:
          rows(
            Repo.query!("SELECT title,severity,review_count,status FROM incidents WHERE app_id=$1 AND app_version=$2", [
              row.app_id,
              row.version
            ])
          )
      }

      insert_report(%{
        app_id: row.app_id,
        type: "release_postmortem",
        key: key,
        title: "#{app_name} #{row.version} · 7-Tage Release Review",
        body: body
      })
    end
  end

  @doc "Reports visible to the given apps (nil = all); workspace-wide reports (no app) stay included."
  def list_reports(tenant_id, limit \\ 100, app_ids \\ nil) do
    SQL.run(tenant_id, fn ->
      rows(
        Repo.query!(
          "SELECT * FROM insight_reports WHERE ($1::text[] IS NULL OR app_id IS NULL OR app_id=ANY($1)) ORDER BY created_at DESC LIMIT $2",
          [app_ids, limit |> max(1) |> min(500)]
        )
      )
    end)
  end

  @doc "The hourly insight pass (`runScheduledInsights`)."
  def run(tenant_id) do
    %{
      demand: recalculate_feature_demand_scores(tenant_id),
      fixes: verify_known_issue_fixes(tenant_id),
      management: generate_management_summaries(tenant_id),
      weekly: generate_weekly_voc_reports(tenant_id),
      weekly_announcement: announce_weekly_reports(tenant_id),
      team: generate_team_quality_reports(tenant_id),
      postmortems: generate_release_postmortems(tenant_id),
      graph: KnowledgeGraph.sync(tenant_id),
      predictive: Predictive.run(tenant_id)
    }
  end
end
