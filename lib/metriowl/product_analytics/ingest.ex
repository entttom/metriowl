defmodule MetriOwl.ProductAnalytics.Ingest do
  @moduledoc """
  Stores the events of one ingestion request (`POST /api/v0/event` with one object, `/api/v0/events` with an array of
  at most 25, as the Aptabase server allows).

  Order of work: key → tenant (`Keys.resolve/1`), settings, validation of every event (`Payload.normalize/3`), debug
  filter, daily tenant quota, then **one transaction** in the tenant schema:

  1. sessions of the batch are read; events of a session past `max_events_per_session` are dropped
  2. every event gets an installation id: its own `props.installation_id`, else one sent by another event of the same
     session (this request or earlier)
  3. sessions are upserted (`pa_sessions`), events are inserted in one `INSERT … SELECT FROM unnest(…)`, events of a
     session that just learned its installation id get it too
  4. installations are upserted (first/last seen, current version; `LEAST`/`GREATEST`, so the order of requests does
     not matter) and the newest `feature_state` per installation replaces the stored state when it is newer
     (client timestamp)

  Rows are locked in sorted key order, so concurrent requests of the same app cannot deadlock. Raw SQL is used for
  speed; it runs only after the key check, as system work scoped to the key's app (no policies are bypassed for
  users).

  There is no event id in the Aptabase protocol: a request the Swift SDK retries after a timeout can be stored twice.
  Identical events in the same second are legitimate (two taps), so nothing is deduplicated.
  """

  alias MetriOwl.Insights.SQL
  alias MetriOwl.{MachineRateLimit, Repo}
  alias MetriOwl.ProductAnalytics.{Config, FeatureState, Geo, Keys, Payload, Rejections, UserHash}

  @max_batch 25

  @type result :: %{accepted: non_neg_integer(), rejected: non_neg_integer(), errors: [map()]}

  @doc "Maximum number of events per request (as the Aptabase server)."
  def max_batch, do: @max_batch

  @doc """
  Ingests raw events (decoded JSON maps) sent with `app_key`. Returns `{:ok, result}` (also when some events were
  invalid), `{:error, :no_valid_events, result}` when none was valid, or `{:error, reason}` with `:missing_key`,
  `:invalid_key`, `:key_disabled`, `:too_many_events`, `:quota_exceeded`.
  """
  @spec ingest(term(), [term()], keyword()) ::
          {:ok, result()} | {:error, :no_valid_events, result()} | {:error, atom()}
  def ingest(app_key, raw_events, opts \\ []) when is_list(raw_events) do
    with :ok <- batch_size(raw_events),
         {:ok, resolved} <- Keys.resolve(app_key) do
      ingest_resolved(resolved, raw_events, opts)
    end
  end

  @doc """
  Like `ingest/3` for a key already resolved with `Keys.resolve/1` (the controller resolves it before reading the
  body, so the lookup is not repeated).

  Option `:client` – what the controller knows about the sender: `%{ip:, user_agent:, headers:, trusted_proxy:}`.
  The User-Agent completes web SDK events; the IP address is used (in memory only) for the daily user hash and the
  GeoIP lookup when the workspace enabled them, and is never stored.
  """
  @spec ingest_resolved(map(), [term()], keyword()) ::
          {:ok, result()} | {:error, :no_valid_events, result()} | {:error, atom()}
  def ingest_resolved(%{tenant_id: tenant_id, key: key}, raw_events, opts \\ []) when is_list(raw_events) do
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)

    client = Keyword.get(opts, :client, %{})
    resolved = %{tenant_id: tenant_id, key: key}

    with :ok <- batch_size(raw_events) do
      settings = Config.get(tenant_id)
      {valid, errors} = validate(raw_events, key.platform, now, Map.get(client, :user_agent))
      stored = if settings.store_debug_events, do: valid, else: Enum.reject(valid, & &1.is_debug)
      result = %{accepted: length(valid), rejected: length(errors), errors: Enum.take(errors, 5)}
      count(resolved, "invalid_event", length(errors))
      count(resolved, "debug_not_stored", length(valid) - length(stored))

      cond do
        valid == [] ->
          {:error, :no_valid_events, result}

        stored == [] ->
          {:ok, result}

        not within_quota?(tenant_id, length(stored), settings.daily_event_limit) ->
          count(resolved, "quota_exceeded", length(stored))
          {:error, :quota_exceeded}

        true ->
          stored = enrich(stored, client, settings)
          dropped = store(tenant_id, key, stored, settings, now, client)
          count(resolved, "session_limit", dropped)
          {:ok, %{result | accepted: result.accepted - dropped, rejected: result.rejected + dropped}}
      end
    end
  end

  defp count(_resolved, _reason, n) when n <= 0, do: :ok
  defp count(resolved, reason, n), do: Rejections.record(resolved, reason, n)

  # Country/region (one lookup per request: all events share the sender) and empty hash slots.
  defp enrich(events, client, settings) do
    geo = if settings.geo_enabled, do: Geo.lookup(client), else: %{country: "", region: ""}
    Enum.map(events, &Map.merge(&1, %{country_code: geo.country, region_name: geo.region, user_hash: nil}))
  end

  defp batch_size(events) when length(events) > @max_batch, do: {:error, :too_many_events}
  defp batch_size(_events), do: :ok

  defp validate(raw_events, platform, now, user_agent) do
    raw_events
    |> Enum.with_index()
    |> Enum.reduce({[], []}, fn {raw, index}, {ok, errors} ->
      case Payload.normalize(raw, platform, now, user_agent) do
        {:ok, event} -> {[event | ok], errors}
        {:error, reason} -> {ok, [%{index: index, error: reason, detail: Payload.reason(reason)} | errors]}
      end
    end)
    |> then(fn {ok, errors} -> {Enum.reverse(ok), Enum.reverse(errors)} end)
  end

  # Per node, fixed UTC day windows (Hammer); the counter is the abuse guard, not billing.
  defp within_quota?(tenant_id, count, limit) do
    case MachineRateLimit.hit("pa_quota:" <> tenant_id, 86_400_000, limit, count) do
      {:allow, _} -> true
      {:deny, _} -> false
    end
  end

  # ------------------------------------------------------------------------------------------------ storage

  # Returns the number of events dropped by the per-session limit.
  defp store(tenant_id, key, events, settings, now, client) do
    app_id = key.app_id
    received = naive(now)

    SQL.run(tenant_id, fn ->
      known = known_sessions(app_id, events |> Enum.map(& &1.session_id) |> Enum.uniq())
      {events, dropped} = apply_session_limit(events, known, settings.max_events_per_session)

      if events != [] do
        batch_ids = batch_installations(events)
        events = Enum.map(events, &resolve_installation(&1, batch_ids, known))
        events = if settings.user_hash_enabled, do: user_hashes(app_id, events, known, client, now), else: events
        sessions = upsert_sessions(app_id, events)
        insert_events(app_id, key.id, events, received)
        backfill(app_id, events, known)
        upsert_installations(app_id, events, sessions)
        apply_feature_states(app_id, events)
        touch_key(key.id, received)
      end

      dropped
    end)
  end

  defp known_sessions(app_id, session_ids) do
    Repo.query!(
      """
      SELECT session_id, installation_id, event_count, user_hash FROM pa_sessions
      WHERE app_id = $1 AND session_id = ANY($2)
      """,
      [app_id, session_ids]
    )
    |> SQL.rows()
    |> Map.new(
      &{&1["session_id"],
       %{installation_id: &1["installation_id"], count: &1["event_count"], user_hash: &1["user_hash"]}}
    )
  end

  # The first hash of a session is kept for all its events (an IP change must not split a session).
  defp user_hashes(app_id, events, known, client, now) do
    ip = Map.get(client, :ip)

    if is_binary(ip) do
      salts = UserHash.salts(app_id, Enum.map(events, & &1.day), DateTime.to_date(now))
      agent = Map.get(client, :user_agent)

      {events, _seen} =
        Enum.map_reduce(events, %{}, fn event, seen ->
          hash =
            Map.get(seen, event.session_id) || get_in(known, [event.session_id, :user_hash]) ||
              UserHash.hash(salts[event.day], ip, UserHash.agent(event, agent))

          {%{event | user_hash: hash}, if(hash, do: Map.put_new(seen, event.session_id, hash), else: seen)}
        end)

      events
    else
      events
    end
  end

  defp apply_session_limit(events, known, max) do
    {kept, _counts, dropped} =
      Enum.reduce(events, {[], %{}, 0}, fn event, {kept, counts, dropped} ->
        seen = Map.get_lazy(counts, event.session_id, fn -> get_in(known, [event.session_id, :count]) || 0 end)

        if seen >= max,
          do: {kept, counts, dropped + 1},
          else: {[event | kept], Map.put(counts, event.session_id, seen + 1), dropped}
      end)

    {Enum.reverse(kept), dropped}
  end

  defp batch_installations(events) do
    Enum.reduce(events, %{}, fn
      %{installation_id: nil}, acc -> acc
      event, acc -> Map.put_new(acc, event.session_id, event.installation_id)
    end)
  end

  defp resolve_installation(%{installation_id: nil} = event, batch_ids, known) do
    %{event | installation_id: batch_ids[event.session_id] || get_in(known, [event.session_id, :installation_id])}
  end

  defp resolve_installation(event, _batch_ids, _known), do: event

  defp upsert_sessions(app_id, events) do
    rows =
      events
      |> Enum.group_by(& &1.session_id)
      |> Enum.sort_by(fn {session_id, _} -> session_id end)
      |> Enum.map(fn {session_id, list} ->
        first = Enum.min_by(list, & &1.event_at, DateTime)
        last = Enum.max_by(list, & &1.event_at, DateTime)
        installation = Enum.find_value(list, & &1.installation_id)
        {session_id, installation, first, naive(first.event_at), naive(last.event_at), length(list)}
      end)

    Repo.query!(
      """
      INSERT INTO pa_sessions (app_id, session_id, installation_id, platform, app_version, os_name, is_debug,
                               started_at, last_event_at, event_count, os_version, device_model, country_code,
                               region_name, engine_name, user_hash)
      SELECT $1, v.sid, v.iid, v.platform, v.version, v.os, v.debug, v.started, v.last, v.n, v.os_version, v.device,
             v.country, v.region, v.engine, v.hash
      FROM unnest($2::text[], $3::text[], $4::text[], $5::text[], $6::text[], $7::boolean[], $8::timestamp[],
                  $9::timestamp[], $10::bigint[], $11::text[], $12::text[], $13::text[], $14::text[], $15::text[],
                  $16::text[])
        AS v(sid, iid, platform, version, os, debug, started, last, n, os_version, device, country, region, engine,
             hash)
      ON CONFLICT (app_id, session_id) DO UPDATE SET
        installation_id = COALESCE(pa_sessions.installation_id, EXCLUDED.installation_id),
        user_hash = COALESCE(pa_sessions.user_hash, EXCLUDED.user_hash),
        country_code = CASE WHEN pa_sessions.country_code = '' THEN EXCLUDED.country_code
                            ELSE pa_sessions.country_code END,
        region_name = CASE WHEN pa_sessions.region_name = '' THEN EXCLUDED.region_name ELSE pa_sessions.region_name END,
        started_at = LEAST(pa_sessions.started_at, EXCLUDED.started_at),
        last_event_at = GREATEST(pa_sessions.last_event_at, EXCLUDED.last_event_at),
        event_count = pa_sessions.event_count + EXCLUDED.event_count
      RETURNING session_id, installation_id, started_at
      """,
      [
        app_id,
        Enum.map(rows, &elem(&1, 0)),
        Enum.map(rows, &elem(&1, 1)),
        Enum.map(rows, &elem(&1, 2).platform),
        Enum.map(rows, &elem(&1, 2).app_version),
        Enum.map(rows, &elem(&1, 2).os_name),
        Enum.map(rows, &elem(&1, 2).is_debug),
        Enum.map(rows, &elem(&1, 3)),
        Enum.map(rows, &elem(&1, 4)),
        Enum.map(rows, &elem(&1, 5)),
        Enum.map(rows, &elem(&1, 2).os_version),
        Enum.map(rows, &elem(&1, 2).device_model),
        Enum.map(rows, &elem(&1, 2).country_code),
        Enum.map(rows, &elem(&1, 2).region_name),
        Enum.map(rows, &elem(&1, 2).engine_name),
        Enum.map(rows, &elem(&1, 2).user_hash)
      ]
    )
    |> SQL.rows()
    |> Map.new(&{&1["session_id"], %{installation_id: &1["installation_id"], started_at: &1["started_at"]}})
  end

  defp insert_events(app_id, key_id, events, received) do
    Repo.query!(
      """
      INSERT INTO pa_events (app_id, key_id, platform, event_name, event_at, day, received_at, session_id,
                             installation_id, is_debug, app_version, app_build, os_name, os_version, locale,
                             device_model, sdk_version, props, country_code, region_name, engine_name,
                             engine_version, user_hash)
      SELECT $1, $2, v.platform, v.name, v.at, v.day, $3, v.sid, v.iid, v.debug, v.version, v.build, v.os,
             v.os_version, v.locale, v.device, v.sdk, v.props, v.country, v.region, v.engine, v.engine_version,
             v.hash
      FROM unnest($4::text[], $5::text[], $6::timestamp[], $7::date[], $8::text[], $9::text[], $10::boolean[],
                  $11::text[], $12::text[], $13::text[], $14::text[], $15::text[], $16::text[], $17::text[],
                  $18::jsonb[], $19::text[], $20::text[], $21::text[], $22::text[], $23::text[])
        AS v(platform, name, at, day, sid, iid, debug, version, build, os, os_version, locale, device, sdk, props,
             country, region, engine, engine_version, hash)
      """,
      [
        app_id,
        key_id,
        received,
        Enum.map(events, & &1.platform),
        Enum.map(events, & &1.event_name),
        Enum.map(events, &naive(&1.event_at)),
        Enum.map(events, & &1.day),
        Enum.map(events, & &1.session_id),
        Enum.map(events, & &1.installation_id),
        Enum.map(events, & &1.is_debug),
        Enum.map(events, & &1.app_version),
        Enum.map(events, & &1.app_build),
        Enum.map(events, & &1.os_name),
        Enum.map(events, & &1.os_version),
        Enum.map(events, & &1.locale),
        Enum.map(events, & &1.device_model),
        Enum.map(events, & &1.sdk_version),
        Enum.map(events, & &1.props),
        Enum.map(events, & &1.country_code),
        Enum.map(events, & &1.region_name),
        Enum.map(events, & &1.engine_name),
        Enum.map(events, & &1.engine_version),
        Enum.map(events, & &1.user_hash)
      ]
    )
  end

  # Sessions that had no installation id before this request but got one now: their earlier events inherit it.
  defp backfill(app_id, events, known) do
    pairs =
      events
      |> Enum.filter(
        &(&1.installation_id && Map.has_key?(known, &1.session_id) &&
            is_nil(get_in(known, [&1.session_id, :installation_id])))
      )
      |> Enum.uniq_by(& &1.session_id)
      |> Enum.sort_by(& &1.session_id)

    if pairs != [] do
      Repo.query!(
        """
        UPDATE pa_events e SET installation_id = v.iid
        FROM unnest($2::text[], $3::text[]) AS v(sid, iid)
        WHERE e.app_id = $1 AND e.session_id = v.sid AND e.installation_id IS NULL
        """,
        [app_id, Enum.map(pairs, & &1.session_id), Enum.map(pairs, & &1.installation_id)]
      )
    end
  end

  defp upsert_installations(app_id, events, sessions) do
    rows =
      events
      |> Enum.filter(& &1.installation_id)
      |> Enum.group_by(& &1.installation_id)
      |> Enum.sort_by(fn {id, _} -> id end)
      |> Enum.map(fn {id, list} ->
        first = Enum.min_by(list, & &1.event_at, DateTime)
        last = Enum.max_by(list, & &1.event_at, DateTime)
        # A session that started before this request (events without the id) moves first_seen back.
        started =
          list
          |> Enum.map(&get_in(sessions, [&1.session_id, :started_at]))
          |> Enum.reject(&is_nil/1)
          |> Enum.concat([naive(first.event_at)])
          |> Enum.min(NaiveDateTime)

        %{id: id, first: first, last: last, first_at: started, last_at: naive(last.event_at)}
      end)

    if rows != [] do
      Repo.query!(
        """
        INSERT INTO pa_installations (app_id, installation_id, platform, first_seen_at, last_seen_at, first_version,
                                      current_version, current_build, os_name, os_version, is_debug)
        SELECT $1, v.iid, v.platform, v.first_at, v.last_at, v.first_version, v.version, v.build, v.os,
               v.os_version, v.debug
        FROM unnest($2::text[], $3::text[], $4::timestamp[], $5::timestamp[], $6::text[], $7::text[], $8::text[],
                    $9::text[], $10::text[], $11::boolean[])
          AS v(iid, platform, first_at, last_at, first_version, version, build, os, os_version, debug)
        ON CONFLICT (app_id, installation_id) DO UPDATE SET
          first_version = CASE WHEN EXCLUDED.first_seen_at < pa_installations.first_seen_at
                               THEN EXCLUDED.first_version ELSE pa_installations.first_version END,
          first_seen_at = LEAST(pa_installations.first_seen_at, EXCLUDED.first_seen_at),
          current_version = CASE WHEN EXCLUDED.last_seen_at >= pa_installations.last_seen_at
                                 THEN EXCLUDED.current_version ELSE pa_installations.current_version END,
          current_build = CASE WHEN EXCLUDED.last_seen_at >= pa_installations.last_seen_at
                               THEN EXCLUDED.current_build ELSE pa_installations.current_build END,
          os_name = CASE WHEN EXCLUDED.last_seen_at >= pa_installations.last_seen_at
                         THEN EXCLUDED.os_name ELSE pa_installations.os_name END,
          os_version = CASE WHEN EXCLUDED.last_seen_at >= pa_installations.last_seen_at
                            THEN EXCLUDED.os_version ELSE pa_installations.os_version END,
          platform = CASE WHEN EXCLUDED.last_seen_at >= pa_installations.last_seen_at
                          THEN EXCLUDED.platform ELSE pa_installations.platform END,
          last_seen_at = GREATEST(pa_installations.last_seen_at, EXCLUDED.last_seen_at)
        """,
        [
          app_id,
          Enum.map(rows, & &1.id),
          Enum.map(rows, & &1.last.platform),
          Enum.map(rows, & &1.first_at),
          Enum.map(rows, & &1.last_at),
          Enum.map(rows, & &1.first.app_version),
          Enum.map(rows, & &1.last.app_version),
          Enum.map(rows, & &1.last.app_build),
          Enum.map(rows, & &1.last.os_name),
          Enum.map(rows, & &1.last.os_version),
          Enum.map(rows, & &1.first.is_debug)
        ]
      )
    end
  end

  defp apply_feature_states(app_id, events) do
    states =
      events
      |> Enum.filter(&(&1.event_name == FeatureState.event_name() and &1.installation_id))
      |> Enum.group_by(& &1.installation_id)
      |> Enum.map(fn {id, list} -> {id, Enum.max_by(list, & &1.event_at, DateTime)} end)
      |> Enum.sort_by(&elem(&1, 0))

    if states != [] do
      Repo.query!(
        """
        UPDATE pa_installations i SET feature_state = v.state, feature_state_at = v.at
        FROM unnest($2::text[], $3::jsonb[], $4::timestamp[]) AS v(iid, state, at)
        WHERE i.app_id = $1 AND i.installation_id = v.iid
          AND (i.feature_state_at IS NULL OR i.feature_state_at <= v.at)
        """,
        [
          app_id,
          Enum.map(states, &elem(&1, 0)),
          Enum.map(states, fn {_, event} -> FeatureState.from_props(event.props) end),
          Enum.map(states, fn {_, event} -> naive(event.event_at) end)
        ]
      )
    end
  end

  defp touch_key(key_id, now) do
    Repo.query!(
      """
      UPDATE pa_app_keys SET last_used_at = $2
      WHERE id = $1 AND (last_used_at IS NULL OR last_used_at < $2::timestamp - interval '1 minute')
      """,
      [key_id, now]
    )
  end

  defp naive(%DateTime{} = at), do: at |> DateTime.to_naive() |> NaiveDateTime.truncate(:microsecond)
end
