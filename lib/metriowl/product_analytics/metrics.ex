defmodule MetriOwl.ProductAnalytics.Metrics do
  @moduledoc """
  Usage metrics (overview, daily trend, breakdowns). Definitions (also shown in the UI and in
  `docs/PRODUCT_ANALYTICS.md`):

  * **Active installation in a period** – an installation id with at least one event (debug builds excluded unless
    `debug`) whose UTC day lies in the period. Counted once per period: the number of distinct installations, never a
    sum of daily values.
  * **Active installations 1/7/30/90 days** – the same for the 1, 7, 30, 90 UTC days ending with the last day of the
    selected range.
  * **New installation** – an installation whose first event ever seen by MetriOwl lies in the period.
  * **Returning installation** – active in the period (resp. on the day) and first seen before it.
  * **Session** – one SDK session id; counted once per period (a session crossing midnight counts on both days of a
    daily series). Sessions are not installations.
  * **Events per session** – events ÷ sessions of the period.
  * **Installation coverage** – share of events that carry (or inherited) an installation id. Without installation
    ids every installation figure is `nil` ("not available"); sessions are shown instead and never relabelled.
  * **Change** – relative change against the period of equal length right before (`nil` without a baseline).

  Raw events exist for `Retention.raw_from/2 .. today`. Days before come from the daily aggregates: event and
  session counts and new installations are additive there; distinct installations over several days are not
  available (`partial: true`), and with a version/platform/OS filter the daily active installations of those days
  are the sum of the matching aggregate rows (an installation that updated that day can count twice).
  """

  import MetriOwl.ProductAnalytics.SQLMacros

  alias MetriOwl.ProductAnalytics.{Config, Filters, Query, Retention}

  @ef MetriOwl.ProductAnalytics.SQLMacros.event_filter()
  @debug_r MetriOwl.ProductAnalytics.SQLMacros.debug_rollup()
  @rollup_ok MetriOwl.ProductAnalytics.SQLMacros.rollup_ok()
  @if MetriOwl.ProductAnalytics.SQLMacros.installation_filter()

  # Without dimension filters the exact total rows ("*"), otherwise the matching combination rows.
  @rollup_rows """
    (#{@rollup_ok} AND
     #{@debug_r} AND
     (CASE WHEN $4::text IS NULL AND $5::text IS NULL AND $6::text IS NULL
          THEN r.platform = '*' AND r.app_version = '*' AND r.os_name = '*'
          ELSE r.platform <> '*' AND ($4::text IS NULL OR r.platform = $4::text)
           AND ($5::text IS NULL OR r.app_version = $5::text) AND ($6::text IS NULL OR r.os_name = $6::text) END))
  """

  @type stats :: %{
          events: non_neg_integer(),
          sessions: non_neg_integer(),
          active_installations: non_neg_integer() | nil,
          new_installations: non_neg_integer() | nil,
          returning_installations: non_neg_integer() | nil,
          events_per_session: float() | nil,
          coverage: float() | nil
        }

  # ------------------------------------------------------------------------------------------------ overview

  @doc """
  Overview of the filtered range: `%{current, previous, change, windows, raw_from, partial, has_installations}` or
  `nil` when the actor may not see the app.
  """
  def overview(actor, %{} = filters, opts \\ []) do
    with %{} = ctx <- Query.ctx(actor, opts),
         scope when scope != :none <- Query.scope(ctx, filters.app_id) do
      settings = Config.get(ctx.tenant_id)
      raw_from = Retention.raw_from(ctx.today, settings)
      prev = Filters.previous(filters)

      Query.run(ctx, fn ->
        current = period(scope, filters, filters.from, filters.to, raw_from)
        previous = period(scope, prev, prev.from, prev.to, raw_from)

        %{
          current: current,
          previous: previous,
          change: change(current, previous),
          windows: windows(scope, %{filters | from_at: nil, to_at: nil}, raw_from),
          raw_from: raw_from,
          partial: Date.compare(filters.from, raw_from) == :lt,
          # Dashboard-wide filters need raw events: aggregated days are left out, not counted as zero.
          filtered_partial: Filters.raw_only?(filters) and Date.compare(filters.from, raw_from) == :lt,
          previous_partial: Date.compare(prev.from, raw_from) == :lt,
          has_installations: (current.coverage || 0) > 0 or (current.new_installations || 0) > 0
        }
      end)
    else
      _ -> nil
    end
  end

  @doc false
  def period(scope, filters, from, to, raw_from) do
    raw_start = Enum.max([from, raw_from], Date)
    old = rollup_totals(scope, filters, from, Enum.min([to, Date.add(raw_from, -1)], Date))

    raw =
      if Date.compare(raw_start, to) == :gt,
        do: nil,
        else: raw_totals(scope, filters, raw_start, to)

    events = old.events + ((raw && raw.events) || 0)
    sessions = old.sessions + ((raw && raw.sessions) || 0)
    with_installation = old.with_installation + ((raw && raw.with_installation) || 0)
    new = old.new + ((raw && raw.new) || 0)
    users = old.users + ((raw && raw.users) || 0)
    user_days = old.user_days + ((raw && raw.user_days) || 0)
    raw_complete? = Date.compare(from, raw_from) != :lt

    %{
      events: events,
      sessions: sessions,
      # Average over the days that have user hashes (before the hash existed, or with it switched off, days have none).
      users: if(users > 0, do: users / max(user_days, 1)),
      median_duration_s: if(raw && raw_complete?, do: raw.median_duration_s),
      active_installations: if(raw && raw_complete?, do: raw.active),
      new_installations: if(events > 0 or new > 0, do: new, else: 0),
      returning_installations: if(raw && raw_complete?, do: raw.returning),
      events_per_session: if(sessions > 0, do: events / sessions),
      coverage: if(events > 0, do: with_installation / events)
    }
    |> blank_installations()
  end

  # Without any installation id the installation figures are "not available", not 0.
  defp blank_installations(%{coverage: coverage, new_installations: new} = stats) when coverage in [nil, 0.0] do
    if new in [nil, 0],
      do: %{stats | active_installations: nil, new_installations: nil, returning_installations: nil},
      else: stats
  end

  defp blank_installations(stats), do: stats

  defp raw_totals(scope, filters, from, to) do
    params = filter_params(scope, filters, from, to)

    [row] =
      sql(
        """
        SELECT COUNT(*)::bigint AS events,
               COUNT(DISTINCT (e.app_id || ':' || e.session_id) COLLATE "C")::bigint AS sessions,
               COUNT(DISTINCT (e.app_id || ':' || e.installation_id) COLLATE "C")::bigint AS active,
               COUNT(e.installation_id)::bigint AS with_installation
        FROM pa_events e WHERE
        """ <> @ef,
        params
      )

    [split] =
      sql(
        """
        SELECT COUNT(*) FILTER (WHERE i.first_seen_at < $2::date)::bigint AS returning,
               COUNT(*) FILTER (WHERE i.first_seen_at >= $2::date)::bigint AS new_active
        FROM (SELECT DISTINCT e.app_id, e.installation_id FROM pa_events e
              WHERE e.installation_id IS NOT NULL AND
        """ <>
          @ef <>
          """
          ) a
          JOIN pa_installations i ON i.app_id = a.app_id AND i.installation_id = a.installation_id
          """,
        params
      )

    [new] =
      sql(
        """
        SELECT COUNT(*)::bigint AS n FROM pa_installations i
        WHERE i.first_seen_at >= $2::date AND i.first_seen_at < ($3::date + 1) AND
        """ <> @if,
        params
      )

    # Distinct user hashes per day (they rotate daily, so days are added up).
    [users] =
      sql(
        """
        SELECT COALESCE(SUM(n), 0)::bigint AS n, COUNT(*)::bigint AS days FROM (
          SELECT e.day, COUNT(DISTINCT (e.app_id || ':' || e.user_hash) COLLATE "C") AS n FROM pa_events e
          WHERE e.user_hash IS NOT NULL AND
        """ <> @ef <> " GROUP BY e.day) d",
        params
      )

    [duration] =
      sql(
        """
        SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY EXTRACT(EPOCH FROM (s.last_event_at - s.started_at)))::float8
                 AS median
        FROM pa_sessions s
        JOIN (SELECT DISTINCT e.app_id, e.session_id FROM pa_events e WHERE
        """ <> @ef <> ") a ON s.app_id = a.app_id AND s.session_id = a.session_id",
        params
      )

    %{
      users: users["n"],
      user_days: users["days"],
      median_duration_s: duration["median"],
      events: row["events"],
      sessions: row["sessions"],
      active: row["active"],
      with_installation: row["with_installation"],
      returning: split["returning"],
      new: new["n"]
    }
  end

  defp rollup_totals(scope, filters, from, to) do
    if Date.compare(from, to) == :gt do
      %{events: 0, sessions: 0, with_installation: 0, new: 0, users: 0, user_days: 0}
    else
      [row] =
        sql(
          """
          SELECT COALESCE(SUM(events), 0)::bigint AS events, COALESCE(SUM(sessions), 0)::bigint AS sessions,
                 COALESCE(SUM(events_with_installation), 0)::bigint AS with_installation,
                 COALESCE(SUM(new_installations), 0)::bigint AS new, COALESCE(SUM(users), 0)::bigint AS users,
                 COUNT(DISTINCT r.day) FILTER (WHERE r.users > 0)::bigint AS user_days
          FROM pa_daily_rollups r
          WHERE ($1::text[] IS NULL OR r.app_id = ANY($1::text[])) AND r.day BETWEEN $2::date AND $3::date
            AND #{@rollup_rows}
          """,
          filter_params(scope, filters, from, to)
        )

      %{
        events: row["events"],
        sessions: row["sessions"],
        with_installation: row["with_installation"],
        new: row["new"],
        users: row["users"],
        user_days: row["user_days"]
      }
    end
  end

  defp windows(scope, filters, raw_from) do
    to = filters.to
    from = Date.add(to, -89)

    [row] =
      sql(
        """
        SELECT COUNT(DISTINCT (e.app_id || ':' || e.installation_id) COLLATE "C") FILTER (WHERE e.day >= $8::date)::bigint AS d1,
               COUNT(DISTINCT (e.app_id || ':' || e.installation_id) COLLATE "C") FILTER (WHERE e.day >= $9::date)::bigint AS d7,
               COUNT(DISTINCT (e.app_id || ':' || e.installation_id) COLLATE "C") FILTER (WHERE e.day >= $10::date)::bigint AS d30,
               COUNT(DISTINCT (e.app_id || ':' || e.installation_id) COLLATE "C")::bigint AS d90
        FROM pa_events e WHERE
        """ <> @ef,
        filter_params(scope, filters, from, to) ++ [to, Date.add(to, -6), Date.add(to, -29)]
      )

    for {key, days} <- [d1: 1, d7: 7, d30: 30, d90: 90], into: %{} do
      available = Date.compare(Date.add(to, 1 - days), raw_from) != :lt
      {key, if(available, do: row[Atom.to_string(key)])}
    end
  end

  defp change(current, previous) do
    for key <- [
          :events,
          :sessions,
          :users,
          :median_duration_s,
          :active_installations,
          :new_installations,
          :events_per_session
        ],
        into: %{} do
      {key, pct(Map.get(current, key), Map.get(previous, key))}
    end
  end

  @doc "Relative change `(a - b) / b`, nil without a baseline."
  def pct(a, b) when is_number(a) and is_number(b) and b > 0, do: (a - b) / b
  def pct(_a, _b), do: nil

  # ------------------------------------------------------------------------------------------------ daily

  @doc """
  One row per UTC day of the range: `%{date, active_installations, new_installations, returning_installations,
  sessions, events, source: :raw | :aggregate}`. Days before the raw boundary come from the aggregates.
  """
  def daily(actor, filters, opts \\ []) do
    with %{} = ctx <- Query.ctx(actor, opts),
         scope when scope != :none <- Query.scope(ctx, filters.app_id) do
      raw_from = Retention.raw_from(ctx.today, Config.get(ctx.tenant_id))
      Query.run(ctx, fn -> daily_rows(scope, filters, raw_from) end)
    else
      _ -> []
    end
  end

  @doc false
  def daily_rows(scope, filters, raw_from) do
    raw_start = Enum.max([filters.from, raw_from], Date)
    old_end = Enum.min([filters.to, Date.add(raw_from, -1)], Date)

    raw =
      if Date.compare(raw_start, filters.to) == :gt, do: %{}, else: raw_daily(scope, filters, raw_start, filters.to)

    old =
      if Date.compare(filters.from, old_end) == :gt, do: %{}, else: rollup_daily(scope, filters, filters.from, old_end)

    has_ids? =
      Enum.any?(Map.values(raw) ++ Map.values(old), &((&1.active_installations || 0) > 0 or &1.new_installations > 0))

    Date.range(filters.from, filters.to)
    |> Enum.map(fn day ->
      row =
        Map.get(raw, day) || Map.get(old, day) ||
          %{
            events: 0,
            sessions: 0,
            users: 0,
            active_installations: 0,
            new_installations: 0,
            returning_installations: 0,
            source: if(Date.compare(day, raw_from) == :lt, do: :aggregate, else: :raw)
          }

      row = Map.put(row, :date, day)

      if has_ids?,
        do: row,
        else: %{row | active_installations: nil, new_installations: nil, returning_installations: nil}
    end)
  end

  defp raw_daily(scope, filters, from, to) do
    params = filter_params(scope, filters, from, to)

    counts =
      sql(
        """
        SELECT e.day, COUNT(*)::bigint AS events, COUNT(DISTINCT (e.app_id || ':' || e.session_id) COLLATE "C")::bigint AS sessions,
               COUNT(DISTINCT (e.app_id || ':' || e.user_hash) COLLATE "C")::bigint AS users
        FROM pa_events e WHERE
        """ <> @ef <> " GROUP BY e.day",
        params
      )

    split =
      sql(
        """
        SELECT a.day, COUNT(*)::bigint AS active,
               COUNT(*) FILTER (WHERE i.first_seen_at < a.day)::bigint AS returning
        FROM (SELECT DISTINCT e.day, e.app_id, e.installation_id FROM pa_events e
              WHERE e.installation_id IS NOT NULL AND
        """ <>
          @ef <>
          """
          ) a
          JOIN pa_installations i ON i.app_id = a.app_id AND i.installation_id = a.installation_id
          GROUP BY a.day
          """,
        params
      )
      |> Map.new(&{&1["day"], &1})

    new =
      sql(
        """
        SELECT (i.first_seen_at)::date AS day, COUNT(*)::bigint AS n FROM pa_installations i
        WHERE i.first_seen_at >= $2::date AND i.first_seen_at < ($3::date + 1) AND
        """ <> @if <> " GROUP BY 1",
        params
      )
      |> Map.new(&{&1["day"], &1["n"]})

    Map.new(counts, fn row ->
      s = Map.get(split, row["day"], %{})

      {row["day"],
       %{
         events: row["events"],
         sessions: row["sessions"],
         users: row["users"],
         active_installations: s["active"] || 0,
         new_installations: Map.get(new, row["day"], 0),
         returning_installations: s["returning"] || 0,
         source: :raw
       }}
    end)
  end

  defp rollup_daily(scope, filters, from, to) do
    sql(
      """
      SELECT r.day, SUM(events)::bigint AS events, SUM(sessions)::bigint AS sessions,
             SUM(active_installations)::bigint AS active, SUM(new_installations)::bigint AS new,
             SUM(users)::bigint AS users
      FROM pa_daily_rollups r
      WHERE ($1::text[] IS NULL OR r.app_id = ANY($1::text[])) AND r.day BETWEEN $2::date AND $3::date
        AND #{@rollup_rows}
      GROUP BY r.day
      """,
      filter_params(scope, filters, from, to)
    )
    |> Map.new(fn row ->
      {row["day"],
       %{
         events: row["events"],
         sessions: row["sessions"],
         users: row["users"],
         active_installations: row["active"],
         new_installations: row["new"],
         returning_installations: max(row["active"] - row["new"], 0),
         source: :aggregate
       }}
    end)
  end

  # ------------------------------------------------------------------------------------------------ series

  @doc """
  Time series in the granularity of the filters (`hour`, `day`, `week`, `month`): one bucket per period with
  `%{date, period_end, complete, partial, events, sessions, users, active_installations, new_installations,
  returning_installations}`. `date` is a `NaiveDateTime` for hours, else the first day of the period.

  Hours come from the raw events only. Weeks and months add up the days (events, sessions, users – user hashes
  rotate daily – and new installations); distinct active installations of a week or month are counted from the raw
  events and are `nil` for periods that reach into aggregated days. `partial` marks periods cut by the range.
  """
  def series(actor, filters, opts \\ []) do
    case filters.granularity do
      :hour -> hourly(actor, filters, opts)
      :day -> actor |> daily(filters, opts) |> Enum.map(&day_bucket(&1, opts))
      unit -> periodic(actor, filters, unit, opts)
    end
  end

  defp day_bucket(row, opts) do
    today = Keyword.get(opts, :today, Date.utc_today())
    Map.merge(row, %{period_end: row.date, complete: Date.compare(row.date, today) == :lt, partial: false})
  end

  defp hourly(actor, filters, opts) do
    with %{} = ctx <- Query.ctx(actor, opts),
         scope when scope != :none <- Query.scope(ctx, filters.app_id) do
      now = Keyword.get_lazy(opts, :now, &NaiveDateTime.utc_now/0)
      params = filter_params(scope, filters, filters.from, filters.to)

      {counts, new} =
        Query.run(ctx, fn ->
          counts =
            sql(
              """
              SELECT date_trunc('hour', e.event_at) AS hour, COUNT(*)::bigint AS events,
                     COUNT(DISTINCT (e.app_id || ':' || e.session_id) COLLATE "C")::bigint AS sessions,
                     COUNT(DISTINCT (e.app_id || ':' || e.installation_id) COLLATE "C")::bigint AS active,
                     COUNT(DISTINCT (e.app_id || ':' || e.user_hash) COLLATE "C")::bigint AS users
              FROM pa_events e WHERE
              """ <> @ef <> " GROUP BY 1",
              params
            )
            |> Map.new(&{NaiveDateTime.truncate(&1["hour"], :second), &1})

          new =
            sql(
              """
              SELECT date_trunc('hour', i.first_seen_at) AS hour, COUNT(*)::bigint AS n FROM pa_installations i
              WHERE i.first_seen_at >= $2::date AND i.first_seen_at < ($3::date + 1) AND
              """ <> @if <> " GROUP BY 1",
              params
            )
            |> Map.new(&{NaiveDateTime.truncate(&1["hour"], :second), &1["n"]})

          {counts, new}
        end)

      start = filters.from_at || NaiveDateTime.new!(filters.from, ~T[00:00:00])
      last = Enum.min([NaiveDateTime.new!(filters.to, ~T[23:00:00]), hour_of(now)], NaiveDateTime)
      has_ids? = Enum.any?(counts, fn {_h, r} -> r["active"] > 0 end)

      start
      |> Stream.iterate(&NaiveDateTime.add(&1, 3600))
      |> Enum.take_while(&(NaiveDateTime.compare(&1, last) != :gt))
      |> Enum.map(fn hour ->
        row = Map.get(counts, hour, %{})
        active = row["active"] || 0
        n = Map.get(new, hour, 0)

        %{
          date: hour,
          period_end: hour,
          complete: NaiveDateTime.compare(NaiveDateTime.add(hour, 3600), now) != :gt,
          partial: false,
          events: row["events"] || 0,
          sessions: row["sessions"] || 0,
          users: row["users"] || 0,
          active_installations: if(has_ids?, do: active),
          new_installations: if(has_ids?, do: n),
          returning_installations: if(has_ids?, do: max(active - n, 0)),
          source: :raw
        }
      end)
    else
      _ -> []
    end
  end

  defp hour_of(%NaiveDateTime{} = at), do: %{NaiveDateTime.truncate(at, :second) | minute: 0, second: 0}

  defp periodic(actor, filters, unit, opts) do
    with %{} = ctx <- Query.ctx(actor, opts),
         scope when scope != :none <- Query.scope(ctx, filters.app_id) do
      today = Keyword.get(opts, :today, ctx.today)
      raw_from = Retention.raw_from(ctx.today, Config.get(ctx.tenant_id))

      {days, active} =
        Query.run(ctx, fn ->
          days = daily_rows(scope, filters, raw_from)

          active =
            sql(
              """
              SELECT date_trunc($8::text, e.day)::date AS period,
                     COUNT(DISTINCT (e.app_id || ':' || e.installation_id) COLLATE "C")::bigint AS active
              FROM pa_events e WHERE
              """ <> @ef <> " GROUP BY 1",
              filter_params(scope, filters, Enum.max([filters.from, raw_from], Date), filters.to) ++
                [Atom.to_string(unit)]
            )
            |> Map.new(&{&1["period"], &1["active"]})

          {days, active}
        end)

      days
      |> Enum.group_by(&period_start(&1.date, unit))
      |> Enum.sort_by(fn {start, _} -> start end, Date)
      |> Enum.map(fn {start, rows} ->
        stop = period_end(start, unit)
        partial? = Date.compare(start, filters.from) == :lt or Date.compare(stop, filters.to) == :gt
        raw? = Date.compare(Enum.max([start, filters.from], Date), raw_from) != :lt
        ids? = Enum.any?(rows, &(&1.active_installations != nil))
        a = if raw? and ids?, do: Map.get(active, start, 0)
        n = if ids?, do: rows |> Enum.map(&(&1.new_installations || 0)) |> Enum.sum()

        %{
          date: start,
          period_end: stop,
          complete: Date.compare(stop, today) == :lt,
          partial: partial?,
          events: sum(rows, :events),
          sessions: sum(rows, :sessions),
          users: sum(rows, :users),
          active_installations: a,
          new_installations: n,
          returning_installations: if(a && n, do: max(a - n, 0)),
          source: if(raw?, do: :raw, else: :aggregate)
        }
      end)
    else
      _ -> []
    end
  end

  defp sum(rows, key), do: rows |> Enum.map(&(Map.get(&1, key) || 0)) |> Enum.sum()

  @doc false
  def period_start(date, :week), do: Date.beginning_of_week(date)
  def period_start(date, :month), do: Date.beginning_of_month(date)

  @doc false
  def period_end(date, :week), do: Date.end_of_week(date)
  def period_end(date, :month), do: Date.end_of_month(date)

  # ------------------------------------------------------------------------------------------------ breakdowns

  @dimensions ~w(app_version app_build os_name os_version platform device_model country_code region_name engine_name)a

  @doc "Allowed breakdown dimensions."
  def dimensions, do: @dimensions

  @doc """
  Breakdown of the raw part of the range by `dimension` (`:app_version`, `:app_build` (version and build number),
  `:os_name`, `:os_version`, `:platform`, `:device_model`): `[%{value, active_installations, sessions, events, share}]`, top 50 by installations (or events
  without installation ids). `share` = active installations (or events) of the value ÷ the total of the range.
  """
  def breakdown(actor, filters, dimension, opts \\ []) when dimension in @dimensions do
    with %{} = ctx <- Query.ctx(actor, opts),
         scope when scope != :none <- Query.scope(ctx, filters.app_id) do
      raw_from = Retention.raw_from(ctx.today, Config.get(ctx.tenant_id))
      from = Enum.max([filters.from, raw_from], Date)

      Query.run(ctx, fn ->
        params = filter_params(scope, filters, from, filters.to)
        rows = breakdown_rows(dimension, params)

        [total] =
          sql(
            """
            SELECT COUNT(DISTINCT (e.app_id || ':' || e.installation_id) COLLATE "C")::bigint AS active, COUNT(*)::bigint AS events
            FROM pa_events e WHERE
            """ <> @ef,
            params
          )

        by_installations? = total["active"] > 0

        Enum.map(rows, fn row ->
          %{
            value: row["value"],
            active_installations: if(by_installations?, do: row["active"]),
            sessions: row["sessions"],
            events: row["events"],
            share:
              if(by_installations?,
                do: row["active"] / total["active"],
                else: if(total["events"] > 0, do: row["events"] / total["events"])
              )
          }
        end)
      end)
    else
      _ -> []
    end
  end

  @select """
  COUNT(DISTINCT (e.app_id || ':' || e.installation_id) COLLATE "C")::bigint AS active,
  COUNT(DISTINCT (e.app_id || ':' || e.session_id) COLLATE "C")::bigint AS sessions, COUNT(*)::bigint AS events
  """

  defp breakdown_rows(:app_version, params),
    do:
      sql(
        "SELECT e.app_version AS value, " <>
          @select <> " FROM pa_events e WHERE " <> @ef <> " GROUP BY 1 ORDER BY 2 DESC, 4 DESC LIMIT 50",
        params
      )

  defp breakdown_rows(:app_build, params),
    do:
      sql(
        "SELECT CASE WHEN e.app_build = '' THEN e.app_version ELSE e.app_version || ' (' || e.app_build || ')' END AS value, " <>
          @select <> " FROM pa_events e WHERE " <> @ef <> " GROUP BY 1 ORDER BY 2 DESC, 4 DESC LIMIT 50",
        params
      )

  defp breakdown_rows(:os_name, params),
    do:
      sql(
        "SELECT e.os_name AS value, " <>
          @select <> " FROM pa_events e WHERE " <> @ef <> " GROUP BY 1 ORDER BY 2 DESC, 4 DESC LIMIT 50",
        params
      )

  defp breakdown_rows(:os_version, params),
    do:
      sql(
        "SELECT e.os_name || ' ' || e.os_version AS value, " <>
          @select <> " FROM pa_events e WHERE " <> @ef <> " GROUP BY 1 ORDER BY 2 DESC, 4 DESC LIMIT 50",
        params
      )

  defp breakdown_rows(:platform, params),
    do:
      sql(
        "SELECT e.platform AS value, " <>
          @select <> " FROM pa_events e WHERE " <> @ef <> " GROUP BY 1 ORDER BY 2 DESC, 4 DESC LIMIT 50",
        params
      )

  defp breakdown_rows(:country_code, params),
    do:
      sql(
        "SELECT e.country_code AS value, " <>
          @select <>
          " FROM pa_events e WHERE e.country_code <> '' AND " <> @ef <> " GROUP BY 1 ORDER BY 2 DESC, 4 DESC LIMIT 250",
        params
      )

  defp breakdown_rows(:region_name, params),
    do:
      sql(
        "SELECT e.country_code || ' · ' || e.region_name AS value, " <>
          @select <>
          " FROM pa_events e WHERE e.region_name <> '' AND " <> @ef <> " GROUP BY 1 ORDER BY 2 DESC, 4 DESC LIMIT 50",
        params
      )

  defp breakdown_rows(:engine_name, params),
    do:
      sql(
        "SELECT e.engine_name AS value, " <>
          @select <>
          " FROM pa_events e WHERE e.engine_name <> '' AND " <> @ef <> " GROUP BY 1 ORDER BY 2 DESC, 4 DESC LIMIT 50",
        params
      )

  defp breakdown_rows(:device_model, params),
    do:
      sql(
        "SELECT e.device_model AS value, " <>
          @select <> " FROM pa_events e WHERE " <> @ef <> " GROUP BY 1 ORDER BY 2 DESC, 4 DESC LIMIT 50",
        params
      )

  # ------------------------------------------------------------------------------------------------ apps compared

  @doc """
  Whether the figures of `filters` mix several apps: no app is selected and more than one of `apps` (rows of
  `apps/2`) has data. Version numbers, builds and retention are only shown per app then.
  """
  def mixed?(%{app_id: nil}, apps), do: Enum.count(apps, & &1.has_data) > 1
  def mixed?(_filters, _apps), do: false

  @doc """
  The apps of the scope side by side: `[%{app_id, active_installations, installations_change, sessions,
  sessions_change, events}]` for every app with events in the range or in the period before, most active
  installations first. Same definitions as `overview/3`: installations are nil without installation ids and for
  ranges that reach into the aggregated days; changes compare with the period of equal length right before.
  """
  def by_app(actor, filters, opts \\ []) do
    with %{} = ctx <- Query.ctx(actor, opts),
         scope when scope != :none <- Query.scope(ctx, filters.app_id) do
      raw_from = Retention.raw_from(ctx.today, Config.get(ctx.tenant_id))
      prev = Filters.previous(filters)

      Query.run(ctx, fn ->
        current = app_totals(scope, filters, filters.from, filters.to, raw_from)
        previous = app_totals(scope, prev, prev.from, prev.to, raw_from)

        (Map.keys(current) ++ Map.keys(previous))
        |> Enum.uniq()
        |> Enum.map(fn app_id ->
          now = app_figures(current[app_id], Date.compare(filters.from, raw_from) != :lt)
          before = app_figures(previous[app_id], Date.compare(prev.from, raw_from) != :lt)

          %{
            app_id: app_id,
            active_installations: now.active,
            installations_change: pct(now.active, before.active),
            sessions: now.sessions,
            sessions_change: pct(now.sessions, before.sessions),
            events: now.events
          }
        end)
        |> Enum.sort_by(&{-(&1.active_installations || 0), -&1.sessions, -&1.events, &1.app_id})
      end)
    else
      _ -> []
    end
  end

  # An app without events in the period has no active installations (0); events without installation ids say nothing
  # about installations (nil), and neither do aggregated days.
  defp app_figures(nil, complete?), do: %{active: if(complete?, do: 0), sessions: 0, events: 0}

  defp app_figures(row, complete?) do
    %{
      active: if(complete? and row.with_installation > 0, do: row.active),
      sessions: row.sessions,
      events: row.events
    }
  end

  # Raw days plus the daily aggregates before `raw_from` (events and sessions are additive there).
  defp app_totals(scope, filters, from, to, raw_from) do
    raw_start = Enum.max([from, raw_from], Date)
    old_end = Enum.min([to, Date.add(raw_from, -1)], Date)

    raw =
      if Date.compare(raw_start, to) == :gt do
        []
      else
        sql(
          """
          SELECT e.app_id, COUNT(DISTINCT e.installation_id COLLATE "C")::bigint AS active,
                 COUNT(DISTINCT e.session_id COLLATE "C")::bigint AS sessions, COUNT(*)::bigint AS events,
                 COUNT(e.installation_id)::bigint AS with_installation
          FROM pa_events e WHERE
          """ <> @ef <> " GROUP BY 1",
          filter_params(scope, filters, raw_start, to)
        )
      end

    old =
      if Date.compare(from, old_end) == :gt do
        []
      else
        sql(
          """
          SELECT r.app_id, 0::bigint AS active, SUM(r.sessions)::bigint AS sessions, SUM(r.events)::bigint AS events,
                 SUM(r.events_with_installation)::bigint AS with_installation
          FROM pa_daily_rollups r
          WHERE ($1::text[] IS NULL OR r.app_id = ANY($1::text[])) AND r.day BETWEEN $2::date AND $3::date
            AND #{@rollup_rows}
          GROUP BY 1
          """,
          filter_params(scope, filters, from, old_end)
        )
      end

    (raw ++ old)
    |> Enum.group_by(& &1["app_id"])
    |> Map.new(fn {app_id, rows} ->
      sum = fn key -> rows |> Enum.map(& &1[key]) |> Enum.sum() end

      {app_id,
       %{
         active: sum.("active"),
         sessions: sum.("sessions"),
         events: sum.("events"),
         with_installation: sum.("with_installation")
       }}
    end)
  end

  # ------------------------------------------------------------------------------------------------ range

  @doc "Resolves the `all` range to the first day with data of the scope (other ranges unchanged)."
  def resolve(actor, filters, opts \\ [])

  def resolve(actor, %{range: "all"} = filters, opts) do
    first =
      with %{} = ctx <- Query.ctx(actor, opts),
           scope when scope != :none <- Query.scope(ctx, filters.app_id) do
        Query.run(ctx, fn ->
          [row] =
            sql(
              """
              SELECT LEAST((SELECT MIN(day) FROM pa_daily_rollups WHERE ($1::text[] IS NULL OR app_id = ANY($1::text[]))),
                           (SELECT MIN(day) FROM pa_events WHERE ($1::text[] IS NULL OR app_id = ANY($1::text[]))))
                     AS first
              """,
              [scope]
            )

          row["first"]
        end)
      else
        _ -> nil
      end

    Filters.resolve_all(filters, first)
  end

  def resolve(actor, %{granularity: :hour, from: from} = filters, opts) do
    # Hours exist only in the raw data period.
    with %{} = ctx <- Query.ctx(actor, opts),
         raw_from = Retention.raw_from(ctx.today, Config.get(ctx.tenant_id)),
         true <- Date.compare(from, raw_from) == :lt do
      %{filters | granularity: :day}
    else
      _ -> filters
    end
  end

  def resolve(_actor, filters, _opts), do: filters

  # ------------------------------------------------------------------------------------------------ apps

  @doc """
  Apps of the actor with analytics status: `[%{app, keys (non-revoked count), has_data, last_event_at}]`. Key counts
  are only filled for admins (keys are an admin topic); everyone sees whether data arrives.
  """
  def apps(actor, opts \\ []) do
    with %{} = ctx <- Query.ctx(actor, opts),
         scope when scope != :none <- Query.scope(ctx, nil) do
      apps = Query.accessible_apps(actor)

      stats =
        Query.run(ctx, fn ->
          sql(
            """
            SELECT a.id AS app_id, k.keys, s.last_event_at, r.last_rollup_day
            FROM apps a
            LEFT JOIN (SELECT app_id, COUNT(*)::bigint AS keys FROM pa_app_keys WHERE status <> 'revoked'
                       GROUP BY 1) k ON k.app_id = a.id
            LEFT JOIN (SELECT app_id, MAX(last_event_at) AS last_event_at FROM pa_sessions GROUP BY 1) s
              ON s.app_id = a.id
            LEFT JOIN (SELECT app_id, MAX(day) AS last_rollup_day FROM pa_daily_rollups GROUP BY 1) r
              ON r.app_id = a.id
            WHERE ($1::text[] IS NULL OR a.id = ANY($1::text[]))
            """,
            [scope]
          )
        end)
        |> Map.new(&{&1["app_id"], &1})

      admin? = MetriOwl.Actor.admin?(actor)

      Enum.map(apps, fn app ->
        s = Map.get(stats, app.id, %{})

        %{
          app: app,
          keys: if(admin?, do: s["keys"] || 0),
          last_event_at: s["last_event_at"],
          has_data: not is_nil(s["last_event_at"]) or not is_nil(s["last_rollup_day"])
        }
      end)
    else
      _ -> []
    end
  end

  @doc """
  Choices for the filters: app versions, OS names, platforms, devices, countries and browsers of the sessions of the
  scope active in the last 90 days (newest activity first, at most 50 each) and event names of the last 90 days.
  """
  def dimension_values(actor, filters, opts \\ []) do
    with %{} = ctx <- Query.ctx(actor, opts),
         scope when scope != :none <- Query.scope(ctx, filters.app_id) do
      Query.run(ctx, fn ->
        rows =
          sql(
            """
            SELECT 'version' AS dim, app_version AS value, MAX(last_event_at) AS last FROM pa_sessions
            WHERE ($1::text[] IS NULL OR app_id = ANY($1::text[])) AND app_version <> ''
              AND last_event_at >= now() - interval '90 days' GROUP BY 2
            UNION ALL
            SELECT 'os' AS dim, os_name AS value, MAX(last_event_at) AS last FROM pa_sessions
            WHERE ($1::text[] IS NULL OR app_id = ANY($1::text[])) AND os_name <> ''
              AND last_event_at >= now() - interval '90 days' GROUP BY 2
            UNION ALL
            SELECT 'platform' AS dim, platform AS value, MAX(last_event_at) AS last FROM pa_sessions
            WHERE ($1::text[] IS NULL OR app_id = ANY($1::text[])) AND last_event_at >= now() - interval '90 days'
            GROUP BY 2
            UNION ALL
            SELECT 'device' AS dim, device_model AS value, MAX(last_event_at) AS last FROM pa_sessions
            WHERE ($1::text[] IS NULL OR app_id = ANY($1::text[])) AND device_model <> ''
              AND last_event_at >= now() - interval '90 days' GROUP BY 2
            UNION ALL
            SELECT 'country' AS dim, country_code AS value, MAX(last_event_at) AS last FROM pa_sessions
            WHERE ($1::text[] IS NULL OR app_id = ANY($1::text[])) AND country_code <> ''
              AND last_event_at >= now() - interval '90 days' GROUP BY 2
            UNION ALL
            SELECT 'browser' AS dim, engine_name AS value, MAX(last_event_at) AS last FROM pa_sessions
            WHERE ($1::text[] IS NULL OR app_id = ANY($1::text[])) AND engine_name <> ''
              AND last_event_at >= now() - interval '90 days' GROUP BY 2
            UNION ALL
            SELECT 'event' AS dim, event_name AS value, MAX(day)::timestamp AS last FROM pa_daily_event_rollups
            WHERE ($1::text[] IS NULL OR app_id = ANY($1::text[])) AND day >= CURRENT_DATE - 90 GROUP BY 2
            UNION ALL
            SELECT 'event' AS dim, event_name AS value, MAX(day)::timestamp AS last FROM pa_events
            WHERE ($1::text[] IS NULL OR app_id = ANY($1::text[])) AND day >= CURRENT_DATE - 1 GROUP BY 2
            """,
            [scope]
          )

        pick = fn dim ->
          rows
          |> Enum.filter(&(&1["dim"] == dim))
          |> Enum.sort_by(& &1["last"], {:desc, NaiveDateTime})
          |> Enum.take(50)
          |> Enum.map(& &1["value"])
        end

        %{
          versions: pick.("version"),
          os_names: pick.("os"),
          platforms: pick.("platform"),
          devices: pick.("device"),
          countries: pick.("country"),
          browsers: pick.("browser"),
          events: "event" |> pick.() |> Enum.uniq() |> Enum.sort()
        }
      end)
    else
      _ -> %{versions: [], os_names: [], platforms: [], devices: [], countries: [], browsers: [], events: []}
    end
  end
end
