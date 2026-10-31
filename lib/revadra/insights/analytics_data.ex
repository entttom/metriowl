defmodule Revadra.Insights.AnalyticsData do
  @moduledoc """
  Data of the `/analytics` page, aggregated in SQL (port of `analyticsPageData` in `src/lib/analytics.ts`, the
  weekly per-app averages of `AnalyticsOverview.tsx` and `aiCostDashboard` of `src/lib/ai-usage.ts`). Windows match
  the page: current = (now − period, now + 1 day), previous = (now − 2·period, now − period); chart buckets are
  `(from, to]` ranges. Only the given apps are read.
  """

  import Revadra.Insights.SQL, only: [rows: 1, one: 1, num: 1, ratio: 2]

  alias Revadra.Insights.SQL
  alias Revadra.Repo

  @doc "Metrics, current/previous window, per-app figures and chart buckets for `app_ids` (a list)."
  def page_data(tenant_id, app_ids, period, buckets) do
    SQL.run(tenant_id, fn ->
      now = SQL.now()
      day = SQL.day_ms()
      at = fn ms -> NaiveDateTime.add(now, ms, :millisecond) end

      params = [
        app_ids,
        at.(-7 * day),
        at.(-30 * day),
        now,
        at.(-period * day),
        at.(day),
        at.(-2 * period * day)
      ]

      per_app =
        rows(
          Repo.query!(
            """
            SELECT r.app_id,COUNT(*) n,COALESCE(SUM(r.rating),0) rating_sum,
              COUNT(*) FILTER (WHERE COALESCE(r.apple_created_at,r.created_at)>=$2) n7,
              COALESCE(SUM(r.rating) FILTER (WHERE COALESCE(r.apple_created_at,r.created_at)>=$2),0) sum7,
              COUNT(*) FILTER (WHERE COALESCE(r.apple_created_at,r.created_at)>=$3) n30,
              COUNT(*) FILTER (WHERE COALESCE(r.published_response_body,'')!='' OR r.status IN ('published','pending_publish')) responded,
              COUNT(*) FILTER (WHERE r.status NOT IN ('published','pending_publish','ignored','no_reply','imported')) open,
              COUNT(*) FILTER (WHERE r.status NOT IN ('published','pending_publish','ignored','no_reply','imported') AND r.sla_due_at IS NOT NULL AND r.sla_due_at<=$4) overdue,
              COUNT(*) FILTER (WHERE r.rating=1) r1,COUNT(*) FILTER (WHERE r.rating=2) r2,COUNT(*) FILTER (WHERE r.rating=3) r3,
              COUNT(*) FILTER (WHERE r.rating=4) r4,COUNT(*) FILTER (WHERE r.rating=5) r5,
              COUNT(*) FILTER (WHERE COALESCE(r.app_version,'')='') unmapped,
              COUNT(*) FILTER (WHERE COALESCE(r.apple_created_at,r.created_at)>=$5 AND COALESCE(r.apple_created_at,r.created_at)<$6) cn,
              COALESCE(SUM(r.rating) FILTER (WHERE COALESCE(r.apple_created_at,r.created_at)>=$5 AND COALESCE(r.apple_created_at,r.created_at)<$6),0) cs,
              COUNT(*) FILTER (WHERE COALESCE(r.apple_created_at,r.created_at)>=$5 AND COALESCE(r.apple_created_at,r.created_at)<$6 AND r.rating<=2) cl,
              COUNT(*) FILTER (WHERE COALESCE(r.apple_created_at,r.created_at)>=$5 AND COALESCE(r.apple_created_at,r.created_at)<$6 AND (COALESCE(r.published_response_body,'')!='' OR r.status IN ('published','pending_publish'))) cr,
              COUNT(*) FILTER (WHERE COALESCE(r.apple_created_at,r.created_at)>=$7 AND COALESCE(r.apple_created_at,r.created_at)<$5) pn,
              COALESCE(SUM(r.rating) FILTER (WHERE COALESCE(r.apple_created_at,r.created_at)>=$7 AND COALESCE(r.apple_created_at,r.created_at)<$5),0) ps,
              COUNT(*) FILTER (WHERE COALESCE(r.apple_created_at,r.created_at)>=$7 AND COALESCE(r.apple_created_at,r.created_at)<$5 AND r.rating<=2) pl,
              COUNT(*) FILTER (WHERE COALESCE(r.apple_created_at,r.created_at)>=$7 AND COALESCE(r.apple_created_at,r.created_at)<$5 AND (COALESCE(r.published_response_body,'')!='' OR r.status IN ('published','pending_publish'))) pr
            FROM reviews r WHERE r.app_id=ANY($1) GROUP BY r.app_id
            """,
            params
          )
        )

      sum = fn key -> per_app |> Enum.map(&num(&1[key])) |> Enum.sum() end
      hours = response_hours(app_ids, params)

      label_counts =
        Repo.query!(
          "SELECT l.name,COUNT(*) count FROM review_label_assignments a JOIN review_labels l ON l.id=a.label_id JOIN reviews r ON r.id=a.review_id WHERE r.app_id=ANY($1) GROUP BY l.name ORDER BY count DESC,l.name LIMIT 15",
          [app_ids]
        )
        |> rows()
        |> Enum.map(&{&1["name"], num(&1["count"])})

      territories =
        Repo.query!(
          "SELECT r.territory,COUNT(*) count FROM reviews r WHERE r.app_id=ANY($1) AND COALESCE(r.territory,'')!='' GROUP BY r.territory ORDER BY count DESC,r.territory LIMIT 15",
          [app_ids]
        )
        |> rows()
        |> Enum.map(&{&1["territory"], num(&1["count"])})

      version_stats =
        Repo.query!(
          "SELECT r.app_version || CASE WHEN COALESCE(r.platform,'')!='' THEN ' · ' || r.platform ELSE '' END version,COUNT(*) count,AVG(r.rating)::float8 average_rating FROM reviews r WHERE r.app_id=ANY($1) AND COALESCE(r.app_version,'')!='' GROUP BY 1 ORDER BY count DESC LIMIT 20",
          [app_ids]
        )
        |> rows()
        |> Enum.map(&%{version: &1["version"], count: num(&1["count"]), average_rating: num(&1["average_rating"])})

      total = sum.("n")
      n7 = sum.("n7")

      metrics = %{
        total: total,
        last7: n7,
        last30: sum.("n30"),
        average_rating: ratio(sum.("rating_sum"), total),
        average_rating7: ratio(sum.("sum7"), n7),
        response_rate: ratio(sum.("responded"), total),
        avg_response_hours: hours.all,
        open: sum.("open"),
        overdue: sum.("overdue"),
        rating_counts: Enum.map(1..5, &%{rating: &1, count: sum.("r#{&1}")}),
        label_counts: label_counts,
        territories: territories,
        version_stats: version_stats,
        unmapped_versions: sum.("unmapped")
      }

      window = fn total, rating_sum, low, responded, avg_hours ->
        %{
          total: total,
          average_rating: ratio(rating_sum, total),
          response_rate: ratio(responded, total),
          avg_response_hours: avg_hours,
          low: low
        }
      end

      per_app_map =
        Map.new(per_app, fn row ->
          cn = num(row["cn"])
          pn = num(row["pn"])

          {row["app_id"],
           %{
             count: cn,
             avg: if(cn > 0, do: num(row["cs"]) / cn, else: nil),
             previous_avg: if(pn > 0, do: num(row["ps"]) / pn, else: nil),
             low: if(cn > 0, do: num(row["cl"]) / cn, else: nil),
             open: num(row["open"]),
             overdue: num(row["overdue"])
           }}
        end)

      %{
        metrics: metrics,
        cur: window.(sum.("cn"), sum.("cs"), sum.("cl"), sum.("cr"), hours.cur),
        prev: window.(sum.("pn"), sum.("ps"), sum.("pl"), sum.("pr"), hours.prev),
        per_app: per_app_map,
        buckets: bucket_stats(app_ids, buckets)
      }
    end)
  end

  defp response_hours(app_ids, [_ids, _cut7, _cut30, _now, cur_from, cur_to, prev_from]) do
    Repo.query!(
      """
      SELECT p.published_at,COALESCE(r.apple_created_at,r.created_at) ts,
        (COALESCE(r.apple_created_at,r.created_at)>=$2 AND COALESCE(r.apple_created_at,r.created_at)<$3) c,
        (COALESCE(r.apple_created_at,r.created_at)>=$4 AND COALESCE(r.apple_created_at,r.created_at)<$2) pv
      FROM reviews r JOIN (SELECT entity_id,MIN(created_at) published_at FROM audit_logs WHERE entity_type='review' AND entity_id IS NOT NULL AND event IN ('review.web_published','review.submitted','review.api_published') GROUP BY entity_id) p ON p.entity_id=r.id
      WHERE r.app_id=ANY($1) AND p.published_at>=COALESCE(r.apple_created_at,r.created_at)
      """,
      [app_ids, cur_from, cur_to, prev_from]
    )
    |> rows()
    |> Enum.reduce(%{all: {0, 0}, cur: {0, 0}, prev: {0, 0}}, fn row, acc ->
      hours = (SQL.ms(row["published_at"]) - SQL.ms(row["ts"])) / 3_600_000
      add = fn {s, n} -> {s + hours, n + 1} end
      acc = %{acc | all: add.(acc.all)}
      acc = if row["c"], do: %{acc | cur: add.(acc.cur)}, else: acc
      if row["pv"], do: %{acc | prev: add.(acc.prev)}, else: acc
    end)
    |> Map.new(fn {key, {s, n}} -> {key, if(n > 0, do: s / n, else: nil)} end)
  end

  defp bucket_stats(_app_ids, []), do: []

  defp bucket_stats(app_ids, buckets) do
    empty = Enum.map(buckets, fn _ -> %{count: 0, rating_sum: 0, neg: 0, mid: 0, pos: 0} end)
    ends = Enum.map(buckets, & &1.to)
    from = List.first(buckets).from
    to = List.last(ends)

    Repo.query!(
      "SELECT COALESCE(r.apple_created_at,r.created_at) at,r.rating FROM reviews r WHERE r.app_id=ANY($1) AND COALESCE(r.apple_created_at,r.created_at)>$2 AND COALESCE(r.apple_created_at,r.created_at)<=$3",
      [app_ids, from, to]
    )
    |> rows()
    |> Enum.reduce(empty, fn row, stats ->
      index = Enum.find_index(ends, &(NaiveDateTime.compare(row["at"], &1) != :gt)) || length(ends) - 1
      rating = num(row["rating"])

      List.update_at(stats, index, fn s ->
        s = %{s | count: s.count + 1, rating_sum: s.rating_sum + rating}

        cond do
          rating <= 2 -> %{s | neg: s.neg + 1}
          rating == 3 -> %{s | mid: s.mid + 1}
          true -> %{s | pos: s.pos + 1}
        end
      end)
    end)
  end

  @doc "Average rating per app and week for the last 8 weeks (`{app_id, weeks_ago} => %{avg, n}`) and open incidents per app."
  def weekly_and_incidents(tenant_id, app_ids) do
    SQL.run(tenant_id, fn ->
      now = SQL.now()

      weekly =
        Repo.query!(
          "SELECT app_id,FLOOR(EXTRACT(EPOCH FROM ($1::timestamp - COALESCE(apple_created_at,created_at)))/604800)::int wk,AVG(rating)::float8 avg,COUNT(*) n FROM reviews WHERE app_id=ANY($2) AND COALESCE(apple_created_at,created_at)>$3 GROUP BY 1,2",
          [now, app_ids, SQL.days_ago(56)]
        )
        |> rows()
        |> Map.new(&{{&1["app_id"], &1["wk"]}, %{avg: &1["avg"], n: num(&1["n"])}})

      incidents =
        Repo.query!(
          "SELECT app_id,COUNT(*) n FROM incidents WHERE status!='resolved' AND app_id=ANY($1) GROUP BY app_id",
          [app_ids]
        )
        |> rows()
        |> Map.new(&{&1["app_id"], num(&1["n"])})

      %{weekly: weekly, incidents: incidents}
    end)
  end

  @doc "Known issues marked fixed for the given apps (fix verification table)."
  def fixed_known_issues(tenant_id, app_ids) do
    SQL.run(tenant_id, fn ->
      rows(
        Repo.query!(
          "SELECT * FROM known_issues WHERE status='fixed' AND app_id=ANY($1) ORDER BY verification_checked_at DESC NULLS LAST,updated_at DESC LIMIT 200",
          [app_ids]
        )
      )
    end)
  end

  @doc "Estimated AI cost this month and overall, by operation (`aiCostDashboard`, reservations excluded)."
  def ai_cost(tenant_id) do
    SQL.run(tenant_id, fn ->
      today = Date.utc_today()
      month_start = NaiveDateTime.new!(Date.beginning_of_month(today), ~T[00:00:00])

      summary = fn since ->
        row =
          one(
            Repo.query!(
              "SELECT COUNT(*) calls,COALESCE(SUM(input_tokens),0) input_tokens,COALESCE(SUM(output_tokens),0) output_tokens,COALESCE(SUM(total_tokens),0) total_tokens,COALESCE(SUM(estimated_cost_usd),0)::float8 cost FROM ai_usage WHERE ($1::timestamp IS NULL OR created_at>=$1) AND operation NOT LIKE '__budget_reservation__:%'",
              [since]
            )
          )

        %{
          calls: num(row["calls"]),
          input_tokens: num(row["input_tokens"]),
          output_tokens: num(row["output_tokens"]),
          total_tokens: num(row["total_tokens"]),
          estimated_cost_usd: num(row["cost"])
        }
      end

      by_operation =
        Repo.query!(
          "SELECT operation,COUNT(*) calls,COALESCE(SUM(total_tokens),0) tokens,COALESCE(SUM(estimated_cost_usd),0)::float8 cost FROM ai_usage WHERE created_at>=$1 AND operation NOT LIKE '__budget_reservation__:%' GROUP BY operation ORDER BY cost DESC,tokens DESC",
          [month_start]
        )
        |> rows()
        |> Enum.map(
          &%{operation: &1["operation"], calls: num(&1["calls"]), tokens: num(&1["tokens"]), cost: num(&1["cost"])}
        )

      %{month: summary.(month_start), all_time: summary.(nil), by_operation: by_operation}
    end)
  end
end
