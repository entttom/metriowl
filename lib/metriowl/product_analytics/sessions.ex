defmodule MetriOwl.ProductAnalytics.Sessions do
  @moduledoc """
  Past sessions (Aptabase's *Sessions* page): `list/3` pages through the sessions that started in the filtered range
  (newest first, 50 per page), filtered by platform, app version, OS, build mode, country, region, device, browser and
  – with `event_name` – sessions that sent that event. `timeline/4` is one session with every event (oldest first)
  and the time between events, plus its error reports.

  Sessions exist as long as the raw data (`raw_retention_days`). Session ids are shown shortened; installation ids
  and user hashes are never returned.
  """

  import MetriOwl.ProductAnalytics.SQLMacros

  alias MetriOwl.ProductAnalytics.{Errors, Live, Query}

  @page 50

  @filter """
  ($1::text[] IS NULL OR s.app_id = ANY($1::text[]))
  AND s.started_at >= $2::date AND s.started_at < ($3::date + 1)
  AND ($4::text IS NULL OR s.platform = $4::text) AND ($5::text IS NULL OR s.app_version = $5::text)
  AND ($6::text IS NULL OR s.os_name = $6::text)
  AND (($7::jsonb->>'debug') = 'include' OR s.is_debug = (($7::jsonb->>'debug') = 'only'))
  AND ($7::jsonb->>'from_at' IS NULL OR s.started_at >= ($7::jsonb->>'from_at')::timestamp)
  AND ($7::jsonb->>'device' IS NULL OR s.device_model = $7::jsonb->>'device')
  AND ($7::jsonb->>'country' IS NULL OR s.country_code = $7::jsonb->>'country')
  AND ($7::jsonb->>'region' IS NULL OR s.region_name = $7::jsonb->>'region')
  AND ($7::jsonb->>'browser' IS NULL OR s.engine_name = $7::jsonb->>'browser')
  AND ($7::jsonb->>'event' IS NULL OR EXISTS (
    SELECT 1 FROM pa_events e WHERE e.app_id = s.app_id AND e.session_id = s.session_id
      AND e.event_name = $7::jsonb->>'event'))
  """

  @doc "Sessions of the range: `%{sessions: [...], total, page, pages}` (nil without access)."
  def list(actor, filters, opts \\ []) do
    with %{} = ctx <- Query.ctx(actor, opts),
         scope when scope != :none <- Query.scope(ctx, filters.app_id) do
      page = opts |> Keyword.get(:page, 1) |> max(1) |> min(1000)
      params = filter_params(scope, filters, filters.from, filters.to)

      Query.run(ctx, fn ->
        rows =
          sql(
            """
            SELECT s.app_id, s.session_id, s.platform, s.app_version, s.os_name, s.os_version, s.device_model,
                   s.country_code, s.region_name, s.engine_name, s.is_debug, s.started_at, s.last_event_at,
                   s.event_count
            FROM pa_sessions s WHERE
            """ <> @filter <> " ORDER BY s.started_at DESC, s.session_id DESC LIMIT $8 OFFSET $9",
            params ++ [@page, (page - 1) * @page]
          )

        [total] = sql("SELECT COUNT(*)::bigint AS n FROM pa_sessions s WHERE " <> @filter, params)

        %{
          sessions: Enum.map(rows, &row/1),
          total: total["n"],
          page: page,
          pages: max(div(total["n"] + @page - 1, @page), 1)
        }
      end)
    else
      _ -> nil
    end
  end

  @doc """
  One session: `%{session, events: [%{name, event_at, gap_s, props, …}], errors: [...]}` or nil. `gap_s` is the time
  since the previous event (nil for the first).
  """
  def timeline(actor, app_id, session_id, opts \\ []) do
    case Live.session(actor, app_id, session_id, opts) do
      %{events: events} = data ->
        {events, _} =
          Enum.map_reduce(events, nil, fn e, previous ->
            gap = if previous, do: NaiveDateTime.diff(e.event_at, previous, :second)
            {Map.put(e, :gap_s, gap), e.event_at}
          end)

        data
        |> Map.put(:events, events)
        |> Map.put(:errors, Errors.for_session(actor, app_id, session_id))

      nil ->
        nil
    end
  end

  defp row(r) do
    %{
      app_id: r["app_id"],
      session_id: r["session_id"],
      session: String.slice(r["session_id"], -8, 8),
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
end
