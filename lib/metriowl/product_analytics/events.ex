defmodule MetriOwl.ProductAnalytics.Events do
  @moduledoc """
  Event analysis: most frequent events, counts per event, daily trend of one event and its property values.

  * **Events** of a name – number of rows; additive over days (days before the raw boundary from the aggregates).
  * **Sessions / installations** of a name – distinct sessions / installation ids with at least one such event in the
    raw part of the range (not available for aggregate-only days).
  * A property filter (`prop_key` = `prop_value`, compared as text) needs raw events; with it the aggregates are not
    used.
  """

  import MetriOwl.ProductAnalytics.SQLMacros

  alias MetriOwl.ProductAnalytics.{Config, Filters, Metrics, Query, Retention}

  @ef MetriOwl.ProductAnalytics.SQLMacros.event_filter()
  @debug_r MetriOwl.ProductAnalytics.SQLMacros.debug_rollup()
  @rollup_ok MetriOwl.ProductAnalytics.SQLMacros.rollup_ok()

  @prop_filter "AND ($8::text IS NULL OR e.props ->> $8::text = $9::text)"
  @prop_filter_numeric " AND ($9::text IS NULL OR e.props ->> $9::text = $10::text)"

  @doc """
  Top events of the range (at most `limit`, default 100): `[%{name, events, sessions, installations, previous_events,
  change}]`, ordered by events.
  """
  def top(actor, filters, opts \\ []) do
    with %{} = ctx <- Query.ctx(actor, opts),
         scope when scope != :none <- Query.scope(ctx, filters.app_id) do
      raw_from = Retention.raw_from(ctx.today, Config.get(ctx.tenant_id))
      limit = opts |> Keyword.get(:limit, 100) |> max(1) |> min(500)
      prev = Filters.previous(filters)

      Query.run(ctx, fn ->
        current = counts(scope, filters, filters.from, filters.to, raw_from)
        previous = counts(scope, prev, prev.from, prev.to, raw_from) |> Map.new(&{&1.name, &1.events})

        current
        |> Enum.sort_by(&{-&1.events, &1.name})
        |> Enum.take(limit)
        |> Enum.map(fn row ->
          before = Map.get(previous, row.name, 0)
          Map.merge(row, %{previous_events: before, change: Metrics.pct(row.events, before)})
        end)
      end)
    else
      _ -> []
    end
  end

  defp counts(scope, filters, from, to, raw_from) do
    raw_start = Enum.max([from, raw_from], Date)
    old_end = Enum.min([to, Date.add(raw_from, -1)], Date)

    raw =
      if Date.compare(raw_start, to) == :gt do
        []
      else
        sql(
          """
          SELECT e.event_name AS name, COUNT(*)::bigint AS events,
                 COUNT(DISTINCT (e.app_id || ':' || e.session_id) COLLATE "C")::bigint AS sessions,
                 COUNT(DISTINCT (e.app_id || ':' || e.installation_id) COLLATE "C")::bigint AS installations
          FROM pa_events e WHERE
          """ <> @ef <> @prop_filter <> " GROUP BY 1",
          filter_params(scope, filters, raw_start, to) ++ prop_params(filters)
        )
      end

    old =
      if Date.compare(from, old_end) == :gt or filters.prop_key do
        []
      else
        sql(
          """
          SELECT r.event_name AS name, SUM(r.events)::bigint AS events FROM pa_daily_event_rollups r
          WHERE ($1::text[] IS NULL OR r.app_id = ANY($1::text[])) AND r.day BETWEEN $2::date AND $3::date
            AND ($4::text IS NULL OR r.platform = $4::text) AND ($5::text IS NULL OR r.app_version = $5::text)
            AND #{@debug_r} AND $6::text IS NULL AND #{@rollup_ok}
          GROUP BY 1
          """,
          filter_params(scope, filters, from, old_end)
        )
      end

    partial? = Date.compare(from, raw_from) == :lt
    old_by_name = Map.new(old, &{&1["name"], &1["events"]})
    names = Enum.uniq(Enum.map(raw, & &1["name"]) ++ Map.keys(old_by_name))
    raw_by_name = Map.new(raw, &{&1["name"], &1})

    Enum.map(names, fn name ->
      r = Map.get(raw_by_name, name, %{})

      %{
        name: name,
        events: (r["events"] || 0) + Map.get(old_by_name, name, 0),
        sessions: if(partial?, do: nil, else: r["sessions"] || 0),
        installations: if(partial?, do: nil, else: r["installations"] || 0)
      }
    end)
  end

  defp prop_params(%{prop_key: key, prop_value: value}) when is_binary(key), do: [key, value || ""]
  defp prop_params(_filters), do: [nil, nil]

  @doc "Daily counts of one event (`filters.event`): `[%{date, events, sessions, installations}]`."
  def series(actor, filters, opts \\ [])

  def series(actor, %{event: name} = filters, opts) when is_binary(name) do
    with %{} = ctx <- Query.ctx(actor, opts),
         scope when scope != :none <- Query.scope(ctx, filters.app_id) do
      raw_from = Retention.raw_from(ctx.today, Config.get(ctx.tenant_id))

      Query.run(ctx, fn ->
        raw =
          sql(
            """
            SELECT e.day, COUNT(*)::bigint AS events,
                   COUNT(DISTINCT (e.app_id || ':' || e.session_id) COLLATE "C")::bigint AS sessions,
                   COUNT(DISTINCT (e.app_id || ':' || e.installation_id) COLLATE "C")::bigint AS installations
            FROM pa_events e WHERE e.event_name = $10::text AND
            """ <> @ef <> @prop_filter <> " GROUP BY 1",
            filter_params(scope, filters, Enum.max([filters.from, raw_from], Date), filters.to) ++
              prop_params(filters) ++ [name]
          )
          |> Map.new(&{&1["day"], &1})

        old =
          if filters.prop_key do
            %{}
          else
            sql(
              """
              SELECT r.day, SUM(r.events)::bigint AS events FROM pa_daily_event_rollups r
              WHERE r.event_name = $8::text AND ($1::text[] IS NULL OR r.app_id = ANY($1::text[]))
                AND r.day BETWEEN $2::date AND $3::date
                AND ($4::text IS NULL OR r.platform = $4::text) AND ($5::text IS NULL OR r.app_version = $5::text)
                AND #{@debug_r} AND $6::text IS NULL AND #{@rollup_ok}
              GROUP BY 1
              """,
              filter_params(scope, filters, filters.from, Date.add(raw_from, -1)) ++ [name]
            )
            |> Map.new(&{&1["day"], &1})
          end

        Enum.map(Date.range(filters.from, filters.to), fn day ->
          cond do
            row = raw[day] ->
              %{date: day, events: row["events"], sessions: row["sessions"], installations: row["installations"]}

            row = old[day] ->
              %{date: day, events: row["events"], sessions: nil, installations: nil}

            Date.compare(day, raw_from) == :lt ->
              %{date: day, events: 0, sessions: nil, installations: nil}

            true ->
              %{date: day, events: 0, sessions: 0, installations: 0}
          end
        end)
      end)
    else
      _ -> []
    end
  end

  def series(_actor, _filters, _opts), do: []

  @doc """
  The series of one event (`filters.event`) in the granularity of the filters: buckets as
  `MetriOwl.ProductAnalytics.Metrics.series/3` with `events`, `sessions`, `installations`. Weeks and months add up
  the events of their days; distinct sessions and installations are only given per day and hour.
  """
  def series_buckets(actor, filters, opts \\ []) do
    case filters.granularity do
      :day ->
        today = Keyword.get(opts, :today, Date.utc_today())

        actor
        |> series(filters, opts)
        |> Enum.map(
          &Map.merge(&1, %{period_end: &1.date, complete: Date.compare(&1.date, today) == :lt, partial: false})
        )

      :hour ->
        compare(actor, filters, [filters.event], Keyword.put(opts, :props, true))
        |> then(fn %{buckets: buckets, series: series} ->
          values = series |> List.first(%{values: []}) |> Map.get(:values)

          Enum.zip_with(buckets, values, fn b, v -> Map.merge(b, %{events: v, sessions: nil, installations: nil}) end)
        end)

      unit ->
        actor
        |> series(filters, opts)
        |> Enum.group_by(&Metrics.period_start(&1.date, unit))
        |> Enum.sort_by(fn {start, _} -> start end, Date)
        |> Enum.map(fn {start, rows} ->
          stop = Metrics.period_end(start, unit)

          %{
            date: start,
            period_end: stop,
            complete: Date.compare(stop, Date.utc_today()) == :lt,
            partial: Date.compare(start, filters.from) == :lt or Date.compare(stop, filters.to) == :gt,
            events: rows |> Enum.map(& &1.events) |> Enum.sum(),
            sessions: nil,
            installations: nil
          }
        end)
    end
  end

  @doc """
  Counts of several events side by side (Aptabase's custom chart): `%{buckets, series: [%{name, values}]}` in the
  granularity of the filters, at most 8 names. Events are additive, so aggregated days count too (except hours).
  With `props: true` the property filter of the filters applies too (raw events only).
  """
  def compare(actor, filters, names, opts \\ []) do
    names = names |> Enum.reject(&(&1 in [nil, ""])) |> Enum.uniq() |> Enum.take(8)

    with true <- names != [],
         %{} = ctx <- Query.ctx(actor, opts),
         scope when scope != :none <- Query.scope(ctx, filters.app_id) do
      raw_from = Retention.raw_from(ctx.today, Config.get(ctx.tenant_id))
      unit = filters.granularity
      props = Keyword.get(opts, :props, false) and is_binary(filters.prop_key)
      old_end = Enum.min([filters.to, Date.add(raw_from, -1)], Date)

      counts =
        Query.run(ctx, fn ->
          raw =
            sql(
              """
              SELECT e.event_name AS name,
                     CASE WHEN $9::text = 'hour' THEN date_trunc('hour', e.event_at) ELSE e.day::timestamp END AS at,
                     COUNT(*)::bigint AS n
              FROM pa_events e WHERE e.event_name = ANY($8::text[]) AND
              """ <> @ef <> " AND ($10::text IS NULL OR e.props ->> $10::text = $11::text) GROUP BY 1, 2",
              filter_params(scope, filters, Enum.max([filters.from, raw_from], Date), filters.to) ++
                [names, Atom.to_string(unit)] ++ if(props, do: prop_params(filters), else: [nil, nil])
            )

          old =
            if unit == :hour or props or Date.compare(filters.from, old_end) == :gt do
              []
            else
              sql(
                """
                SELECT r.event_name AS name, r.day::timestamp AS at, SUM(r.events)::bigint AS n
                FROM pa_daily_event_rollups r
                WHERE r.event_name = ANY($8::text[]) AND ($1::text[] IS NULL OR r.app_id = ANY($1::text[]))
                  AND r.day BETWEEN $2::date AND $3::date
                  AND ($4::text IS NULL OR r.platform = $4::text) AND ($5::text IS NULL OR r.app_version = $5::text)
                  AND #{@debug_r} AND $6::text IS NULL AND #{@rollup_ok}
                GROUP BY 1, 2
                """,
                filter_params(scope, filters, filters.from, old_end) ++ [names]
              )
            end

          (raw ++ old)
          |> Enum.map(fn r -> {r["name"], bucket_key(NaiveDateTime.truncate(r["at"], :second), unit), r["n"]} end)
          |> Enum.group_by(fn {name, key, _} -> {name, key} end, &elem(&1, 2))
          |> Map.new(fn {k, ns} -> {k, Enum.sum(ns)} end)
        end)

      buckets = buckets(filters, unit, opts)

      %{
        buckets: buckets,
        series:
          Enum.map(names, fn name ->
            %{name: name, values: Enum.map(buckets, &Map.get(counts, {name, &1.date}, 0))}
          end)
      }
    else
      _ -> %{buckets: buckets(filters, filters.granularity, opts), series: []}
    end
  end

  defp bucket_key(at, :hour), do: at
  defp bucket_key(at, :day), do: NaiveDateTime.to_date(at)
  defp bucket_key(at, unit), do: Metrics.period_start(NaiveDateTime.to_date(at), unit)

  defp buckets(filters, :hour, opts) do
    now = Keyword.get_lazy(opts, :now, &NaiveDateTime.utc_now/0) |> NaiveDateTime.truncate(:second)
    last = Enum.min([NaiveDateTime.new!(filters.to, ~T[23:00:00]), %{now | minute: 0, second: 0}], NaiveDateTime)

    (filters.from_at || NaiveDateTime.new!(filters.from, ~T[00:00:00]))
    |> Stream.iterate(&NaiveDateTime.add(&1, 3600))
    |> Enum.take_while(&(NaiveDateTime.compare(&1, last) != :gt))
    |> Enum.map(fn h ->
      %{date: h, period_end: h, partial: false, complete: NaiveDateTime.compare(NaiveDateTime.add(h, 3600), now) != :gt}
    end)
  end

  defp buckets(filters, :day, _opts) do
    Enum.map(Date.range(filters.from, filters.to), fn d ->
      %{date: d, period_end: d, partial: false, complete: Date.compare(d, Date.utc_today()) == :lt}
    end)
  end

  defp buckets(filters, unit, _opts) do
    filters.from
    |> Metrics.period_start(unit)
    |> Stream.iterate(&Date.add(Metrics.period_end(&1, unit), 1))
    |> Enum.take_while(&(Date.compare(&1, filters.to) != :gt))
    |> Enum.map(fn start ->
      stop = Metrics.period_end(start, unit)

      %{
        date: start,
        period_end: stop,
        complete: Date.compare(stop, Date.utc_today()) == :lt,
        partial: Date.compare(start, filters.from) == :lt or Date.compare(stop, filters.to) == :gt
      }
    end)
  end

  @doc """
  Most frequent property values of one event in the raw part of the range: `[%{key, value, events}]` (top 50).
  Numbers and booleans are compared as their JSON text.
  """
  def properties(actor, filters, opts \\ [])

  def properties(actor, %{event: name} = filters, opts) when is_binary(name) do
    with %{} = ctx <- Query.ctx(actor, opts),
         scope when scope != :none <- Query.scope(ctx, filters.app_id) do
      raw_from = Retention.raw_from(ctx.today, Config.get(ctx.tenant_id))

      Query.run(ctx, fn ->
        sql(
          """
          SELECT p.key, p.value, COUNT(*)::bigint AS events
          FROM pa_events e CROSS JOIN LATERAL jsonb_each_text(e.props) AS p(key, value)
          WHERE e.event_name = $8::text AND
          """ <> @ef <> " GROUP BY 1, 2 ORDER BY 3 DESC, 1, 2 LIMIT 50",
          filter_params(scope, filters, Enum.max([filters.from, raw_from], Date), filters.to) ++ [name]
        )
        |> Enum.map(&%{key: &1["key"], value: &1["value"], events: &1["events"]})
      end)
    else
      _ -> []
    end
  end

  def properties(_actor, _filters, _opts), do: []

  @doc """
  Statistics of the numeric properties of one event in the raw part of the range (like Aptabase's numeric props):
  `[%{key, count, sum, avg, median, min, max}]`, at most 30 keys by number of values. Only JSON numbers count (a
  number sent as string is a text value).
  """
  def numeric_properties(actor, filters, opts \\ [])

  def numeric_properties(actor, %{event: name} = filters, opts) when is_binary(name) do
    with %{} = ctx <- Query.ctx(actor, opts),
         scope when scope != :none <- Query.scope(ctx, filters.app_id) do
      raw_from = Retention.raw_from(ctx.today, Config.get(ctx.tenant_id))

      Query.run(ctx, fn ->
        sql(
          """
          SELECT p.key, COUNT(*)::bigint AS n, SUM((p.value #>> '{}')::numeric)::float8 AS sum,
                 AVG((p.value #>> '{}')::numeric)::float8 AS avg,
                 percentile_cont(0.5) WITHIN GROUP (ORDER BY (p.value #>> '{}')::float8) AS median,
                 MIN((p.value #>> '{}')::numeric)::float8 AS min, MAX((p.value #>> '{}')::numeric)::float8 AS max
          FROM pa_events e CROSS JOIN LATERAL jsonb_each(e.props) AS p(key, value)
          WHERE jsonb_typeof(p.value) = 'number' AND e.event_name = $8::text AND
          """ <> @ef <> @prop_filter_numeric <> " GROUP BY 1 ORDER BY 2 DESC, 1 LIMIT 30",
          filter_params(scope, filters, Enum.max([filters.from, raw_from], Date), filters.to) ++
            [name] ++ prop_params(filters)
        )
        |> Enum.map(
          &%{
            key: &1["key"],
            count: &1["n"],
            sum: &1["sum"],
            avg: &1["avg"],
            median: &1["median"],
            min: &1["min"],
            max: &1["max"]
          }
        )
      end)
    else
      _ -> []
    end
  end

  def numeric_properties(_actor, _filters, _opts), do: []
end
