defmodule MetriOwl.Insights.AnalyticsData do
  @moduledoc """
  Page-only aggregates of `/analytics` (weekly per-app averages of `AnalyticsOverview.tsx`, open incidents per app,
  fixed known issues for the fix-verification table). Only the given apps are read. The page metrics
  (`analyticsPageData`) come from `MetriOwl.Intelligence.Analytics.page_data/4`, the AI cost from
  `MetriOwl.AI.Usage.cost_dashboard/1`.
  """

  import MetriOwl.Insights.SQL, only: [rows: 1, num: 1]

  alias MetriOwl.Insights.SQL
  alias MetriOwl.Repo

  @day 86_400_000

  @doc """
  Time buckets of the overview for a period of 1, 7, 30 or 90 days (14 daily for 1 and 7, 12 or 26 weekly buckets
  ending with `last_day`, default today):
  `{bucket_days, [%{from_ms, to_ms, from, to}]}` with `from`/`to` as naive UTC datetimes.
  """
  def buckets(period, last_day \\ Date.utc_today()) when period in [1, 7, 30, 90] do
    bucket_days = if period in [1, 7], do: 1, else: 7
    bucket_count = %{1 => 14, 7 => 14, 30 => 12, 90 => 26}[period]
    end_ms = last_day |> NaiveDateTime.new!(~T[23:59:59.999]) |> SQL.ms()

    buckets =
      for i <- 0..(bucket_count - 1) do
        to_ms = end_ms - (bucket_count - 1 - i) * bucket_days * @day
        from_ms = to_ms - bucket_days * @day
        %{from_ms: from_ms, to_ms: to_ms, from: naive(from_ms), to: naive(to_ms)}
      end

    {bucket_days, buckets}
  end

  defp naive(ms), do: ms |> DateTime.from_unix!(:millisecond) |> DateTime.to_naive()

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

  @doc """
  Reviews of one app per star rating (1 to 5) whose store date lies in the last `days` days:
  `%{1 => n, …, 5 => n}`, every rating present (0 when there is none).
  """
  def rating_distribution(tenant_id, app_id, days) when is_binary(app_id) and is_integer(days) and days > 0 do
    counts =
      SQL.run(tenant_id, fn ->
        Repo.query!(
          "SELECT rating,COUNT(*) n FROM reviews WHERE app_id=$1 AND rating BETWEEN 1 AND 5 AND COALESCE(apple_created_at,created_at)>$2 GROUP BY rating",
          [app_id, SQL.days_ago(days)]
        )
        |> rows()
        |> Map.new(&{num(&1["rating"]), num(&1["n"])})
      end)

    Map.new(1..5, &{&1, Map.get(counts, &1, 0)})
  end

  @doc "Like `rating_distribution/3` for the reviews of one UTC day."
  def rating_distribution_on(tenant_id, app_id, %Date{} = day) when is_binary(app_id) do
    counts =
      SQL.run(tenant_id, fn ->
        Repo.query!(
          "SELECT rating,COUNT(*) n FROM reviews WHERE app_id=$1 AND rating BETWEEN 1 AND 5 AND COALESCE(apple_created_at,created_at)>=$2 AND COALESCE(apple_created_at,created_at)<$3 GROUP BY rating",
          [app_id, NaiveDateTime.new!(day, ~T[00:00:00]), NaiveDateTime.new!(Date.add(day, 1), ~T[00:00:00])]
        )
        |> rows()
        |> Map.new(&{num(&1["rating"]), num(&1["n"])})
      end)

    Map.new(1..5, &{&1, Map.get(counts, &1, 0)})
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
end
