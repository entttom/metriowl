defmodule MetriOwl.ProductAnalytics.MonthlyExport do
  @moduledoc """
  Monthly overview for the export page (like Aptabase's export grid): events per calendar month (UTC) and build mode
  of the accessible apps, from the daily aggregates, and whether the raw events of the month still exist (raw export
  `GET /api/usage/export/raw`, admins only). Months before the raw data period are available as aggregated CSV only.
  """

  import MetriOwl.ProductAnalytics.SQLMacros

  alias MetriOwl.ProductAnalytics.{Config, Query, Retention}

  @doc "`[%{month: first day, last: last day, release: n, debug: n, raw: :full | :partial | :none}]`, newest first (nil without access)."
  def months(actor, app_id, opts \\ []) do
    with %{} = ctx <- Query.ctx(actor, opts),
         scope when scope != :none <- Query.scope(ctx, app_id) do
      raw_from = Retention.raw_from(ctx.today, Config.get(ctx.tenant_id))

      Query.run(ctx, fn ->
        sql(
          """
          SELECT date_trunc('month', r.day)::date AS month,
                 COALESCE(SUM(r.events) FILTER (WHERE NOT r.is_debug), 0)::bigint AS release,
                 COALESCE(SUM(r.events) FILTER (WHERE r.is_debug), 0)::bigint AS debug
          FROM pa_daily_rollups r
          WHERE ($1::text[] IS NULL OR r.app_id = ANY($1::text[])) AND r.platform = '*'
          GROUP BY 1 ORDER BY 1 DESC LIMIT 120
          """,
          [scope]
        )
      end)
      |> Enum.map(fn row ->
        last = Date.end_of_month(row["month"])

        raw =
          cond do
            Date.compare(row["month"], raw_from) != :lt -> :full
            Date.compare(last, raw_from) != :lt -> :partial
            true -> :none
          end

        %{month: row["month"], last: last, release: row["release"], debug: row["debug"], raw: raw}
      end)
    else
      _ -> nil
    end
  end
end
