defmodule ReviewRelay.Insights.AnalyticsData do
  @moduledoc """
  Page-only aggregates of `/analytics` (weekly per-app averages of `AnalyticsOverview.tsx`, open incidents per app,
  fixed known issues for the fix-verification table). Only the given apps are read. The page metrics
  (`analyticsPageData`) come from `ReviewRelay.Intelligence.Analytics.page_data/4`, the AI cost from
  `ReviewRelay.AI.Usage.cost_dashboard/1`.
  """

  import ReviewRelay.Insights.SQL, only: [rows: 1, num: 1]

  alias ReviewRelay.Insights.SQL
  alias ReviewRelay.Repo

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
end
