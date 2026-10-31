defmodule Revadra.Insights.InsightEngine do
  @moduledoc """
  Hourly insight reports (port of `src/lib/insight-engine.ts`): feature demand scores, fix verification of known
  issues, management summaries, weekly VoC reports, the workspace-wide team quality report and 7-day release
  retrospectives, followed by the knowledge graph sync and the predictive pass. Reports are write-once per key; the
  NULL app id of workspace-wide reports is compared NULL-safely so reruns never duplicate them.
  """

  import Revadra.Insights.SQL, only: [rows: 1, one: 1, scalar: 1, column: 1, num: 1, avg: 1]

  alias Revadra.Insights.{KnowledgeGraph, Predictive, Recipients, SQL}
  alias Revadra.Repo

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

      Revadra.Audit.log(tenant_id, "known_issue.fix_regression_detected",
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

  @doc "Weekly Voice-of-Customer report per enabled app for the previous ISO week (notifies the app's users)."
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
            weekly_report(tenant_id, app, key, start, stop)
          end
        end)

      %{created: created}
    end)
  end

  defp weekly_report(tenant_id, app, key, start, stop) do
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

    created =
      insert_report(%{
        app_id: app["id"],
        type: "weekly_voc",
        key: key,
        start: SQL.js_iso(start),
        end: SQL.js_iso(stop),
        title: "#{app["name"]} · Voice of Customer",
        body: body
      })

    if created do
      average = :erlang.float_to_binary(stats.average / 1, decimals: 2)

      Recipients.notify_app_users(
        tenant_id,
        app["id"],
        "trend_alert",
        "Wochenbericht: #{app["name"]}",
        "#{stats.count} Reviews · Ø #{average}★ · #{length(features)} priorisierte Feature-Wünsche"
      )
    end

    created
  end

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

  @doc "Per-version release health (port of `releaseHealth` in product-intelligence.ts, used for retrospectives)."
  def release_health(tenant_id), do: SQL.run(tenant_id, &do_release_health/0)

  defp do_release_health do
    rows =
      rows(
        Repo.query!(
          "SELECT app_id,app_version,MAX(platform) platform,COUNT(*) count,AVG(rating)::float8 average,COUNT(*) FILTER (WHERE rating<=2) low,MIN(COALESCE(apple_created_at,created_at)) first,MAX(COALESCE(apple_created_at,created_at)) last FROM reviews WHERE app_version IS NOT NULL AND app_version!='' GROUP BY app_id,app_version,COALESCE(platform,'')",
          []
        )
      )

    rows
    |> Enum.map(fn r ->
      count = num(r["count"])

      %{
        app_id: r["app_id"],
        version: r["app_version"],
        platform: if(r["platform"] in [nil, ""], do: nil, else: r["platform"]),
        count: count,
        average: num(r["average"]),
        low_share: num(r["low"]) / count,
        first: r["first"],
        last: r["last"]
      }
    end)
    |> Enum.group_by(& &1.app_id)
    |> Enum.flat_map(fn {_app, list} ->
      list = Enum.sort_by(list, &SQL.ms(&1.first), :desc)

      list
      |> Enum.with_index()
      |> Enum.map(fn {current, index} ->
        previous = list |> Enum.drop(index + 1) |> Enum.find(&(&1.platform == current.platform))
        average_delta = previous && current.average - previous.average
        low_delta = previous && current.low_share - previous.low_share

        %{
          app_id: current.app_id,
          version: current.version,
          platform: current.platform,
          count: current.count,
          average_rating: current.average,
          low_rating_share: current.low_share,
          first_seen_at: current.first,
          last_seen_at: current.last,
          previous_version: previous && previous.version,
          average_delta: average_delta,
          low_rating_share_delta: low_delta,
          signal: release_signal(current.count, average_delta, low_delta)
        }
      end)
    end)
    |> Enum.sort_by(&SQL.ms(&1.first_seen_at), :desc)
  end

  defp release_signal(count, avg_delta, low_delta) when count >= 3 do
    cond do
      (avg_delta != nil and avg_delta <= -0.75) or (low_delta != nil and low_delta >= 0.25) -> "critical"
      (avg_delta != nil and avg_delta <= -0.4) or (low_delta != nil and low_delta >= 0.15) -> "warning"
      true -> "stable"
    end
  end

  defp release_signal(_count, _avg, _low), do: "stable"

  @doc "7-day retrospective of every version with ≥3 reviews whose first review is at least 7 days old."
  def generate_release_postmortems(tenant_id) do
    SQL.run(tenant_id, fn ->
      apps = Repo.query!("SELECT id,name FROM apps", []) |> rows() |> Map.new(&{&1["id"], &1["name"]})

      created =
        Enum.count(do_release_health(), fn row ->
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
      team: generate_team_quality_reports(tenant_id),
      postmortems: generate_release_postmortems(tenant_id),
      graph: KnowledgeGraph.sync(tenant_id),
      predictive: Predictive.run(tenant_id)
    }
  end
end
