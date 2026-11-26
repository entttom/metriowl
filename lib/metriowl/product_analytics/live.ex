defmodule MetriOwl.ProductAnalytics.Live do
  @moduledoc """
  Live view of the last 30 minutes (server receive time, so wrong device clocks do not hide events):

  * `snapshot/3` – sessions and users active in the last 5 minutes, sessions and events of the last 30 minutes,
    events per minute, the 20 most recent sessions, the 30 most recent events (all by server receive time) and active
    users of the last hour by country and region (only with GeoIP; by the sessions' last client event time)
  * `session/4` – every event of one session (at most 500, oldest first) with its properties

  Session ids are shown shortened; installation ids are never shown. Same app permissions as every other read.
  """

  import MetriOwl.ProductAnalytics.SQLMacros

  alias MetriOwl.ProductAnalytics.{Filters, Query}

  @window_minutes 30

  @doc "Live snapshot for the app filter of `filters` (nil = all accessible apps). nil without access."
  def snapshot(actor, filters, opts \\ []) do
    with %{} = ctx <- Query.ctx(actor, opts),
         scope when scope != :none <- Query.scope(ctx, filters.app_id) do
      now =
        opts |> Keyword.get_lazy(:now, &DateTime.utc_now/0) |> DateTime.to_naive() |> NaiveDateTime.truncate(:second)

      since = NaiveDateTime.add(now, -@window_minutes * 60)
      active_since = NaiveDateTime.add(now, -5 * 60)
      days = [NaiveDateTime.to_date(since), NaiveDateTime.to_date(now)] |> Enum.uniq()

      Query.run(ctx, fn ->
        params = [scope, days, since, Filters.debug_mode(filters)]

        [totals] =
          sql(
            """
            SELECT COUNT(*)::bigint AS events, COUNT(DISTINCT (e.app_id || ':' || e.session_id) COLLATE "C")::bigint AS sessions,
                   COUNT(DISTINCT (e.app_id || ':' || e.session_id) COLLATE "C")
                     FILTER (WHERE e.received_at >= $5::timestamp)::bigint AS active
            FROM pa_events e
            WHERE ($1::text[] IS NULL OR e.app_id = ANY($1::text[])) AND e.day = ANY($2::date[])
              AND e.received_at >= $3::timestamp AND ($4::text = 'include' OR e.is_debug = ($4::text = 'only'))
            """,
            params ++ [active_since]
          )

        per_minute =
          sql(
            """
            SELECT date_trunc('minute', e.received_at) AS minute, COUNT(*)::bigint AS events
            FROM pa_events e
            WHERE ($1::text[] IS NULL OR e.app_id = ANY($1::text[])) AND e.day = ANY($2::date[])
              AND e.received_at >= $3::timestamp AND ($4::text = 'include' OR e.is_debug = ($4::text = 'only'))
            GROUP BY 1
            """,
            params
          )
          |> Map.new(&{&1["minute"], &1["events"]})

        minutes =
          for i <- (@window_minutes - 1)..0//-1 do
            minute = now |> NaiveDateTime.add(-i * 60) |> Map.put(:second, 0) |> Map.put(:microsecond, {0, 6})
            %{minute: minute, events: Map.get(per_minute, minute, 0)}
          end

        # Active users of the last hour by country and region (sessions without a user hash count as one each).
        geo =
          sql(
            """
            SELECT s.country_code, s.region_name,
                   COUNT(DISTINCT COALESCE(s.user_hash, s.app_id || ':' || s.session_id) COLLATE "C")::bigint AS users
            FROM pa_sessions s
            WHERE ($1::text[] IS NULL OR s.app_id = ANY($1::text[])) AND s.last_event_at >= $2::timestamp
              AND s.country_code <> '' AND ($3::text = 'include' OR s.is_debug = ($3::text = 'only'))
            GROUP BY 1, 2 ORDER BY 3 DESC LIMIT 200
            """,
            [scope, NaiveDateTime.add(now, -3600), Filters.debug_mode(filters)]
          )
          |> Enum.map(&%{country: &1["country_code"], region: &1["region_name"], users: &1["users"]})

        [users] =
          sql(
            """
            SELECT COUNT(DISTINCT (e.app_id || ':' || e.user_hash) COLLATE "C")::bigint AS n FROM pa_events e
            WHERE ($1::text[] IS NULL OR e.app_id = ANY($1::text[])) AND e.day = ANY($2::date[])
              AND e.received_at >= $3::timestamp AND e.user_hash IS NOT NULL AND ($4::text = 'include' OR e.is_debug = ($4::text = 'only'))
            """,
            [scope, days, active_since, Filters.debug_mode(filters)]
          )

        sessions =
          sql(
            """
            SELECT s.app_id, s.session_id, s.platform, s.app_version, s.os_name, s.os_version, s.device_model,
                   s.country_code, s.region_name, s.engine_name, s.is_debug, s.started_at, s.last_event_at,
                   s.event_count
            FROM pa_sessions s
            WHERE ($1::text[] IS NULL OR s.app_id = ANY($1::text[])) AND s.last_event_at >= $2::timestamp
              AND ($3::text = 'include' OR s.is_debug = ($3::text = 'only'))
            ORDER BY s.last_event_at DESC LIMIT 20
            """,
            [scope, since, Filters.debug_mode(filters)]
          )
          |> Enum.map(&session_row/1)

        events =
          sql(
            """
            SELECT e.app_id, e.session_id, e.event_name, e.platform, e.app_version, e.os_name, e.event_at, e.received_at
            FROM pa_events e
            WHERE ($1::text[] IS NULL OR e.app_id = ANY($1::text[])) AND e.day = ANY($2::date[])
              AND e.received_at >= $3::timestamp AND ($4::text = 'include' OR e.is_debug = ($4::text = 'only'))
            ORDER BY e.received_at DESC, e.id DESC LIMIT 30
            """,
            params
          )
          |> Enum.map(fn r ->
            %{
              app_id: r["app_id"],
              session: short(r["session_id"]),
              session_id: r["session_id"],
              name: r["event_name"],
              platform: r["platform"],
              app_version: r["app_version"],
              os_name: r["os_name"],
              event_at: r["event_at"],
              received_at: r["received_at"]
            }
          end)

        %{
          now: now,
          window_minutes: @window_minutes,
          active_sessions: totals["active"],
          active_users: users["n"],
          geo: geo,
          sessions: totals["sessions"],
          events: totals["events"],
          per_minute: minutes,
          recent_sessions: sessions,
          recent_events: events
        }
      end)
    else
      _ -> nil
    end
  end

  @doc "One session of an accessible app: `%{session, events: [%{name, event_at, received_at, props}]}` or nil."
  def session(actor, app_id, session_id, opts \\ [])

  def session(actor, app_id, session_id, opts) when is_binary(app_id) and is_binary(session_id) do
    with %{} = ctx <- Query.ctx(actor, opts),
         [_] = scope <- Query.scope(ctx, app_id) do
      Query.run(ctx, fn ->
        case sql(
               """
               SELECT app_id, session_id, platform, app_version, os_name, os_version, device_model, country_code,
                      region_name, engine_name, is_debug, started_at, last_event_at, event_count
               FROM pa_sessions WHERE app_id = ANY($1::text[]) AND session_id = $2
               """,
               [scope, session_id]
             ) do
          [row] ->
            events =
              sql(
                """
                SELECT event_name, event_at, received_at, props, app_version, os_version, device_model
                FROM pa_events WHERE app_id = ANY($1::text[]) AND session_id = $2
                ORDER BY event_at, id LIMIT 500
                """,
                [scope, session_id]
              )
              |> Enum.map(fn e ->
                %{
                  name: e["event_name"],
                  event_at: e["event_at"],
                  received_at: e["received_at"],
                  props: e["props"] || %{},
                  app_version: e["app_version"],
                  os_version: e["os_version"],
                  device_model: e["device_model"]
                }
              end)

            %{session: session_row(row), events: events}

          _ ->
            nil
        end
      end)
    else
      _ -> nil
    end
  end

  def session(_actor, _app_id, _session_id, _opts), do: nil

  defp session_row(r) do
    %{
      app_id: r["app_id"],
      session: short(r["session_id"]),
      session_id: r["session_id"],
      platform: r["platform"],
      app_version: r["app_version"],
      os_name: r["os_name"],
      os_version: r["os_version"],
      device_model: r["device_model"],
      country_code: r["country_code"],
      region_name: r["region_name"],
      engine_name: r["engine_name"],
      is_debug: r["is_debug"],
      started_at: r["started_at"],
      last_event_at: r["last_event_at"],
      duration_s: NaiveDateTime.diff(r["last_event_at"], r["started_at"]),
      event_count: r["event_count"]
    }
  end

  defp short(id) when is_binary(id), do: String.slice(id, -8, 8)
  defp short(_), do: ""
end
