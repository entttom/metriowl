defmodule MetriOwl.ProductAnalytics.Maintenance do
  @moduledoc """
  Hourly per-tenant maintenance (`MetriOwl.Workers.ProductAnalyticsMaintenance`, queue `maintenance`):

  1. **Key expiry** – rotated keys whose grace period is over are revoked; directory rows of deleted keys are removed.
  2. **Rollups** – the daily aggregates (`pa_daily_rollups`, `pa_daily_event_rollups`) are recomputed from the raw
     events for every day that is not final yet: from two days before the newest aggregated day (late events of the
     in-memory SDK queues) or from the first day that was never aggregated, up to today. A day is only recomputed
     while all its raw events still exist.
  3. **Feature snapshot** – today's row of `pa_feature_daily` (last known states, fresh only, debug builds excluded).
  4. **Retention cohorts** – cohorts whose day 30 is over and whose raw data still exists are stored in
     `pa_retention_cohorts` (debug builds excluded).
  5. **Deletion** – raw events of days before `Retention.raw_from/2` (only days already aggregated; debug builds
     after `debug_raw_retention_days` if set), sessions, installations and error reports without activity since
     then, user hash salts older than two days, rejection statistics older than 90 days, and aggregates older than
     `aggregate_retention_days` (if set).
     Raw events are deleted in chunks of 20 000 rows (at most 50 chunks per run) to keep locks short.

  All statements are idempotent; a failed run is simply repeated by the next one.
  """

  import MetriOwl.ProductAnalytics.SQLMacros

  alias MetriOwl.Insights.SQL
  alias MetriOwl.ProductAnalytics.{Config, Keys, Retention, UserHash}

  @chunk 20_000
  @max_chunks 50

  @doc "Runs every step for a tenant. Returns a summary map."
  def run(tenant_id, opts \\ []) do
    today = Keyword.get_lazy(opts, :today, &Date.utc_today/0)
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)
    settings = Config.get(tenant_id)
    expired = Keys.expire(tenant_id, now)

    SQL.run(tenant_id, fn -> cleanup_directory(tenant_id) end)

    rolled = SQL.run(tenant_id, fn -> rollup(today, settings) end)
    SQL.run(tenant_id, fn -> feature_snapshot(today, now, settings) end)
    cohorts = SQL.run(tenant_id, fn -> store_cohorts(today, settings) end)
    pruned = prune(tenant_id, today, settings, rolled.last_day)

    %{expired_keys: expired, rolled_days: rolled.days, cohorts: cohorts, deleted: pruned}
  end

  # ------------------------------------------------------------------------------------------------ keys

  defp cleanup_directory(tenant_id) do
    sql(
      """
      DELETE FROM pa_key_directory d WHERE d.tenant_id = $1
        AND NOT EXISTS (SELECT 1 FROM pa_app_keys k WHERE k.id = d.key_id AND k.status <> 'revoked')
      """,
      [tenant_id]
    )
  end

  # ------------------------------------------------------------------------------------------------ rollups

  @doc false
  def rollup(today, settings) do
    raw_from = Retention.raw_from(today, settings)

    [bounds] =
      sql("SELECT (SELECT MAX(day) FROM pa_daily_rollups) AS last, (SELECT MIN(day) FROM pa_events) AS first", [])

    from =
      case {bounds["last"], bounds["first"]} do
        {_, nil} ->
          nil

        {nil, first} ->
          first

        {last, first} ->
          # two days back for late events, but never below the raw boundary unless days were never aggregated
          candidate = Enum.max([Date.add(last, -2), raw_from], Date)
          candidate = Enum.min([candidate, Date.add(last, 1)], Date)
          Enum.max([candidate, first], Date)
      end

    if from && Date.compare(from, today) != :gt do
      recompute(from, today)
      %{days: Date.diff(today, from) + 1, last_day: today}
    else
      %{days: 0, last_day: bounds["last"]}
    end
  end

  defp recompute(from, to) do
    sql("DELETE FROM pa_daily_rollups WHERE day BETWEEN $1::date AND $2::date", [from, to])
    sql("DELETE FROM pa_daily_event_rollups WHERE day BETWEEN $1::date AND $2::date", [from, to])

    sql(
      """
      INSERT INTO pa_daily_rollups (app_id, day, platform, app_version, os_name, is_debug, events, sessions,
                                    active_installations, new_installations, events_with_installation, users,
                                    updated_at)
      SELECT e.app_id, e.day, e.platform, e.app_version, e.os_name, e.is_debug, COUNT(*), COUNT(DISTINCT e.session_id COLLATE "C"),
             COUNT(DISTINCT e.installation_id COLLATE "C"), 0, COUNT(e.installation_id),
             COUNT(DISTINCT e.user_hash COLLATE "C"), now() AT TIME ZONE 'utc'
      FROM pa_events e WHERE e.day BETWEEN $1::date AND $2::date
      GROUP BY 1, 2, 3, 4, 5, 6
      UNION ALL
      SELECT e.app_id, e.day, '*', '*', '*', e.is_debug, COUNT(*), COUNT(DISTINCT e.session_id COLLATE "C"),
             COUNT(DISTINCT e.installation_id COLLATE "C"), 0, COUNT(e.installation_id),
             COUNT(DISTINCT e.user_hash COLLATE "C"), now() AT TIME ZONE 'utc'
      FROM pa_events e WHERE e.day BETWEEN $1::date AND $2::date
      GROUP BY 1, 2, 6
      """,
      [from, to]
    )

    sql(
      """
      INSERT INTO pa_daily_rollups (app_id, day, platform, app_version, os_name, is_debug, new_installations, updated_at)
      SELECT i.app_id, (i.first_seen_at)::date, i.platform, i.first_version, i.os_name, i.is_debug, COUNT(*),
             now() AT TIME ZONE 'utc'
      FROM pa_installations i WHERE i.first_seen_at >= $1::date AND i.first_seen_at < ($2::date + 1)
      GROUP BY 1, 2, 3, 4, 5, 6
      UNION ALL
      SELECT i.app_id, (i.first_seen_at)::date, '*', '*', '*', i.is_debug, COUNT(*), now() AT TIME ZONE 'utc'
      FROM pa_installations i WHERE i.first_seen_at >= $1::date AND i.first_seen_at < ($2::date + 1)
      GROUP BY 1, 2, 6
      ON CONFLICT (app_id, day, platform, app_version, os_name, is_debug)
      DO UPDATE SET new_installations = EXCLUDED.new_installations
      """,
      [from, to]
    )

    sql(
      """
      INSERT INTO pa_daily_event_rollups (app_id, day, event_name, platform, app_version, is_debug, events, sessions,
                                          installations, users, updated_at)
      SELECT e.app_id, e.day, e.event_name, e.platform, e.app_version, e.is_debug, COUNT(*),
             COUNT(DISTINCT e.session_id COLLATE "C"), COUNT(DISTINCT e.installation_id COLLATE "C"),
             COUNT(DISTINCT e.user_hash COLLATE "C"), now() AT TIME ZONE 'utc'
      FROM pa_events e WHERE e.day BETWEEN $1::date AND $2::date
      GROUP BY 1, 2, 3, 4, 5, 6
      """,
      [from, to]
    )
  end

  # ------------------------------------------------------------------------------------------------ features

  defp feature_snapshot(today, now, settings) do
    fresh =
      now
      |> DateTime.add(-settings.feature_state_max_age_days * 86_400, :second)
      |> DateTime.to_naive()
      |> NaiveDateTime.truncate(:second)

    sql("DELETE FROM pa_feature_daily WHERE day = $1::date", [today])

    sql(
      """
      INSERT INTO pa_feature_daily (app_id, day, feature_key, app_version, reporting, enabled, updated_at)
      SELECT i.app_id, $1::date, k.key, i.current_version, COUNT(*),
             COUNT(*) FILTER (WHERE i.feature_state -> k.key = 'true'::jsonb), now() AT TIME ZONE 'utc'
      FROM pa_installations i CROSS JOIN LATERAL jsonb_object_keys(i.feature_state) AS k(key)
      WHERE i.feature_state_at >= $2::timestamp AND NOT i.is_debug
      GROUP BY 1, 3, 4
      UNION ALL
      SELECT i.app_id, $1::date, k.key, '*', COUNT(*),
             COUNT(*) FILTER (WHERE i.feature_state -> k.key = 'true'::jsonb), now() AT TIME ZONE 'utc'
      FROM pa_installations i CROSS JOIN LATERAL jsonb_object_keys(i.feature_state) AS k(key)
      WHERE i.feature_state_at >= $2::timestamp AND NOT i.is_debug
      GROUP BY 1, 3
      """,
      [today, fresh]
    )

    :ok
  end

  # ------------------------------------------------------------------------------------------------ cohorts

  defp store_cohorts(today, settings) do
    raw_from = Retention.raw_from(today, settings)
    from = Enum.max([raw_from, Date.add(today, -60)], Date)
    to = Date.add(today, -31)

    if Date.compare(from, to) == :gt do
      0
    else
      rows =
        sql(
          """
          WITH c AS (
            SELECT i.app_id, i.installation_id, i.platform, (i.first_seen_at)::date AS cday FROM pa_installations i
            WHERE i.first_seen_at >= $1::date AND i.first_seen_at < ($2::date + 1) AND NOT i.is_debug
          ), r AS (
            SELECT c.app_id, c.platform, c.cday,
              EXISTS (SELECT 1 FROM pa_events e WHERE e.app_id = c.app_id AND e.installation_id = c.installation_id
                      AND e.day = c.cday + 1) AS d1,
              EXISTS (SELECT 1 FROM pa_events e WHERE e.app_id = c.app_id AND e.installation_id = c.installation_id
                      AND e.day = c.cday + 7) AS d7,
              EXISTS (SELECT 1 FROM pa_events e WHERE e.app_id = c.app_id AND e.installation_id = c.installation_id
                      AND e.day = c.cday + 30) AS d30
            FROM c
          )
          INSERT INTO pa_retention_cohorts (app_id, cohort_day, platform, size, d1, d7, d30, updated_at)
          SELECT app_id, cday, platform, COUNT(*), COUNT(*) FILTER (WHERE d1), COUNT(*) FILTER (WHERE d7),
                 COUNT(*) FILTER (WHERE d30), now() AT TIME ZONE 'utc'
          FROM r GROUP BY 1, 2, 3
          UNION ALL
          SELECT app_id, cday, '*', COUNT(*), COUNT(*) FILTER (WHERE d1), COUNT(*) FILTER (WHERE d7),
                 COUNT(*) FILTER (WHERE d30), now() AT TIME ZONE 'utc'
          FROM r GROUP BY 1, 2
          ON CONFLICT (app_id, cohort_day, platform) DO UPDATE SET size = EXCLUDED.size, d1 = EXCLUDED.d1,
            d7 = EXCLUDED.d7, d30 = EXCLUDED.d30, updated_at = EXCLUDED.updated_at
          RETURNING 1
          """,
          [from, to]
        )

      length(rows)
    end
  end

  # ------------------------------------------------------------------------------------------------ deletion

  @doc false
  def prune(tenant_id, today, settings, last_rolled_day) do
    raw_from = Retention.raw_from(today, settings)

    # Never delete raw days that were not aggregated yet.
    limit =
      case last_rolled_day do
        nil -> nil
        last -> Enum.min([raw_from, Date.add(last, 1)], Date)
      end

    events = if limit, do: delete_events(tenant_id, limit), else: 0

    debug_events = delete_debug_events(tenant_id, today, settings, last_rolled_day)

    {sessions, installations, errors, salts} =
      SQL.run(tenant_id, fn ->
        s = sql("DELETE FROM pa_sessions WHERE last_event_at < $1::date RETURNING 1", [raw_from]) |> length()
        i = sql("DELETE FROM pa_installations WHERE last_seen_at < $1::date RETURNING 1", [raw_from]) |> length()
        e = SQL.affected(MetriOwl.Repo.query!("DELETE FROM pa_errors WHERE day < $1::date", [raw_from]))
        sql("DELETE FROM pa_rejections_daily WHERE day < $1::date", [Date.add(today, -90)])
        salts = if settings.user_hash_enabled, do: UserHash.purge(today), else: UserHash.purge_all()
        {s, i, e, salts}
      end)

    aggregates =
      case Retention.aggregate_from(today, settings) do
        nil ->
          0

        from ->
          SQL.run(tenant_id, fn ->
            [
              sql("DELETE FROM pa_daily_rollups WHERE day < $1::date RETURNING 1", [from]),
              sql("DELETE FROM pa_daily_event_rollups WHERE day < $1::date RETURNING 1", [from]),
              sql("DELETE FROM pa_feature_daily WHERE day < $1::date RETURNING 1", [from]),
              sql("DELETE FROM pa_retention_cohorts WHERE cohort_day < $1::date RETURNING 1", [from])
            ]
            |> Enum.map(&length/1)
            |> Enum.sum()
          end)
      end

    %{
      events: events + debug_events,
      sessions: sessions,
      installations: installations,
      errors: errors,
      salts: salts,
      aggregates: aggregates
    }
  end

  # Debug builds may be kept shorter than release builds (`debug_raw_retention_days`, 0 = the same period); only
  # aggregated days are touched.
  defp delete_debug_events(_tenant_id, _today, %{debug_raw_retention_days: 0}, _last_rolled), do: 0
  defp delete_debug_events(_tenant_id, _today, _settings, nil), do: 0

  defp delete_debug_events(tenant_id, today, settings, last_rolled) do
    # Never days that were not aggregated yet.
    before = Enum.min([Date.add(today, 1 - settings.debug_raw_retention_days), Date.add(last_rolled, 1)], Date)

    Enum.reduce_while(1..@max_chunks, 0, fn _, total ->
      n =
        SQL.run(tenant_id, fn ->
          "DELETE FROM pa_events WHERE id IN (SELECT id FROM pa_events WHERE is_debug AND day < $1::date LIMIT $2)"
          |> MetriOwl.Repo.query!([before, @chunk])
          |> SQL.affected()
        end)

      if n < @chunk, do: {:halt, total + n}, else: {:cont, total + n}
    end)
  end

  defp delete_events(tenant_id, before) do
    Enum.reduce_while(1..@max_chunks, 0, fn _, total ->
      n =
        SQL.run(tenant_id, fn ->
          "DELETE FROM pa_events WHERE id IN (SELECT id FROM pa_events WHERE day < $1::date LIMIT $2)"
          |> MetriOwl.Repo.query!([before, @chunk])
          |> SQL.affected()
        end)

      if n < @chunk, do: {:halt, total + n}, else: {:cont, total + n}
    end)
  end
end
