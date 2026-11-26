defmodule MetriOwl.ProductAnalytics.RetentionAnalysis do
  @moduledoc """
  Day-N retention of installation cohorts (only with installation ids).

  * **Cohort** – installations first seen on one UTC day (`first_seen_at`) inside the selected range (optionally per
    platform and first app version).
  * **Day-N retention** (N = 1, 7, 30) – share of the cohort with at least one event on exactly the UTC day
    `cohort day + N`. A cohort counts for day N only when that day is over (`cohort day + N < today`); otherwise the
    value is `nil` ("not yet observable"). The summary rate is Σ returned ÷ Σ cohort size over the cohorts that are
    observable for N.
  * **Returned at all** – share of the cohort with an event on any later day up to today (live cohorts only).

  Cohorts whose day is still within the raw retention are computed live; older cohorts come from
  `pa_retention_cohorts` (stored by the maintenance job once day 30 was over; per platform only, no version filter).
  Cohorts with fewer than `min_cohort` installations (default 5) are listed but marked `small: true`.
  """

  import MetriOwl.ProductAnalytics.SQLMacros

  alias MetriOwl.ProductAnalytics.{Config, Filters, Query, Retention}

  @days [{1, :d1}, {7, :d7}, {30, :d30}]

  @doc """
  `%{cohorts: [%{day, size, d1, d7, d30, returned, small, source}], summary: %{d1, d7, d30}, raw_from}` or nil.
  """
  def cohorts(actor, filters, opts \\ []) do
    with %{} = ctx <- Query.ctx(actor, opts),
         scope when scope != :none <- Query.scope(ctx, filters.app_id) do
      raw_from = Retention.raw_from(ctx.today, Config.get(ctx.tenant_id))
      min_cohort = Keyword.get(opts, :min_cohort, 5)
      today = ctx.today

      Query.run(ctx, fn ->
        live = live(scope, filters, Enum.max([filters.from, raw_from], Date), filters.to)
        stored = stored(scope, filters, filters.from, Enum.min([filters.to, Date.add(raw_from, -1)], Date))

        cohorts =
          (stored ++ live)
          |> Enum.sort_by(& &1.day, Date)
          |> Enum.map(fn c ->
            c
            |> Map.put(:small, c.size < min_cohort)
            |> observable(today)
          end)

        %{cohorts: cohorts, summary: summary(cohorts), raw_from: raw_from}
      end)
    else
      _ -> nil
    end
  end

  defp live(scope, filters, from, to) do
    if Date.compare(from, to) == :gt do
      []
    else
      sql(
        """
        WITH c AS (
          SELECT i.app_id, i.installation_id, (i.first_seen_at)::date AS cday FROM pa_installations i
          WHERE ($1::text[] IS NULL OR i.app_id = ANY($1::text[]))
            AND i.first_seen_at >= $2::date AND i.first_seen_at < ($3::date + 1)
            AND ($4::text IS NULL OR i.platform = $4::text) AND ($5::text IS NULL OR i.first_version = $5::text)
            AND ($6::text = 'include' OR i.is_debug = ($6::text = 'only'))
        )
        SELECT c.cday, COUNT(*)::bigint AS size,
          COUNT(*) FILTER (WHERE EXISTS (SELECT 1 FROM pa_events e WHERE e.app_id = c.app_id
            AND e.installation_id = c.installation_id AND e.day = c.cday + 1))::bigint AS d1,
          COUNT(*) FILTER (WHERE EXISTS (SELECT 1 FROM pa_events e WHERE e.app_id = c.app_id
            AND e.installation_id = c.installation_id AND e.day = c.cday + 7))::bigint AS d7,
          COUNT(*) FILTER (WHERE EXISTS (SELECT 1 FROM pa_events e WHERE e.app_id = c.app_id
            AND e.installation_id = c.installation_id AND e.day = c.cday + 30))::bigint AS d30,
          COUNT(*) FILTER (WHERE EXISTS (SELECT 1 FROM pa_events e WHERE e.app_id = c.app_id
            AND e.installation_id = c.installation_id AND e.day > c.cday))::bigint AS returned
        FROM c GROUP BY c.cday
        """,
        [scope, from, to, filters.platform, filters.version, Filters.debug_mode(filters)]
      )
      |> Enum.map(
        &%{
          day: &1["cday"],
          size: &1["size"],
          d1: &1["d1"],
          d7: &1["d7"],
          d30: &1["d30"],
          returned: &1["returned"],
          source: :raw
        }
      )
    end
  end

  # Stored cohorts are per platform ("*" = all); a version filter cannot be applied to them.
  defp stored(_scope, %{version: version}, _from, _to) when is_binary(version), do: []
  # Stored cohorts exclude debug builds: nothing to show for "only debug builds".
  defp stored(_scope, %{debug_only: true}, _from, _to), do: []

  defp stored(scope, filters, from, to) do
    if Date.compare(from, to) == :gt do
      []
    else
      sql(
        """
        SELECT cohort_day, SUM(size)::bigint AS size, SUM(d1)::bigint AS d1, SUM(d7)::bigint AS d7,
               SUM(d30)::bigint AS d30
        FROM pa_retention_cohorts
        WHERE ($1::text[] IS NULL OR app_id = ANY($1::text[])) AND cohort_day BETWEEN $2::date AND $3::date
          AND platform = COALESCE($4::text, '*')
        GROUP BY 1
        """,
        [scope, from, to, filters.platform]
      )
      |> Enum.map(
        &%{
          day: &1["cohort_day"],
          size: &1["size"],
          d1: &1["d1"],
          d7: &1["d7"],
          d30: &1["d30"],
          returned: nil,
          source: :aggregate
        }
      )
    end
  end

  defp observable(cohort, today) do
    Enum.reduce(@days, cohort, fn {n, key}, c ->
      if Date.compare(Date.add(c.day, n), today) == :lt, do: c, else: Map.put(c, key, nil)
    end)
  end

  defp summary(cohorts) do
    for {_n, key} <- @days, into: %{} do
      eligible = Enum.reject(cohorts, &is_nil(Map.get(&1, key)))
      size = eligible |> Enum.map(& &1.size) |> Enum.sum()
      returned = eligible |> Enum.map(&Map.get(&1, key)) |> Enum.sum()
      {key, %{rate: if(size > 0, do: returned / size), cohort_size: size, returned: returned}}
    end
  end
end
