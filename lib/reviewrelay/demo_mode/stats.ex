defmodule ReviewRelay.DemoMode.Stats do
  @moduledoc """
  Anonymous visitor statistics of the public demo (demo mode only, `ReviewRelay.DemoMode`). Everything is counted on
  the server per sandbox visit (`ReviewRelay.Control.DemoVisit`, `ReviewRelay.Control.DemoEvent`): no tracking
  cookie, no IP address, no user agent string, no third-party service.

    * `meta/2` – where the visitor came from (referrer host, `utm_*`), device class and language at the start
    * `page_view/2`, `action/3` – a page (path with ids replaced by `:id`) or a LiveView event (`compose:ai`, `publish` …)
    * `heartbeat/1` – the open, visible tab reports every 30 s (`assets/js/hooks/demo.js`); at most 90 s count per
      beat, so a forgotten background tab does not inflate the time
    * `dashboard/1` – the figures of `/server/demo-stats`
    * `prune/1` – events older than 90 days are deleted (the visit rows with their counters stay)
  """

  import Ecto.Query, only: [from: 2]

  alias ReviewRelay.Repo

  @max_beat_seconds 90
  @bounce_seconds 30
  @event_retention_days 90

  # Form and filter chatter that is not a deliberate action.
  @ignored_events ~w(validate change form_change filter offline_synced search)

  # -- recording -----------------------------------------------------------------------------------------------------

  @doc """
  Visit metadata from the start form: `params` (`ref` = `document.referrer`, `utm_source`, `utm_medium`,
  `utm_campaign`), the user agent (only classified, never stored) and the locale.
  """
  def meta(params, user_agent, locale, own_host \\ nil) do
    %{
      referrer_host: referrer_host(params["ref"], own_host),
      utm_source: short(params["utm_source"]),
      utm_medium: short(params["utm_medium"]),
      utm_campaign: short(params["utm_campaign"]),
      device: device(user_agent),
      locale: if(locale in ~w(de en), do: locale, else: "de")
    }
  end

  @doc false
  def referrer_host(ref, own_host) do
    with ref when is_binary(ref) and ref != "" <- ref,
         %URI{host: host} when is_binary(host) and host != "" <- URI.parse(ref),
         host = host |> String.downcase() |> String.replace_prefix("www.", ""),
         false <- host == own_host do
      short(host)
    else
      _ -> nil
    end
  end

  @doc false
  def device(user_agent) do
    ua = to_string(user_agent)

    cond do
      ua =~ ~r/iPad|Tablet/i -> "tablet"
      ua =~ ~r/Mobile|Android|iPhone/i -> "mobile"
      true -> "desktop"
    end
  end

  defp short(value) when is_binary(value) do
    case value |> String.trim() |> String.slice(0, 80) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp short(_), do: nil

  @doc "Records a page view (`path` without query; ids become `:id`)."
  def page_view(visit_id, path) when is_binary(visit_id) do
    insert_event(visit_id, "page", normalize_path(path))
    Repo.query!("UPDATE demo_visits SET page_views = page_views + 1 WHERE id = $1::text::uuid", [visit_id])
    :ok
  end

  def page_view(_visit_id, _path), do: :ok

  @doc "Records a LiveView event unless it is form chatter. `params` may add `intent`/`op` (`compose:ai`)."
  def action(visit_id, event, params \\ %{})

  def action(visit_id, event, params) when is_binary(visit_id) and is_binary(event) do
    if trackable?(event) do
      insert_event(visit_id, "action", action_name(event, params))
      Repo.query!("UPDATE demo_visits SET actions = actions + 1 WHERE id = $1::text::uuid", [visit_id])
    end

    :ok
  end

  def action(_visit_id, _event, _params), do: :ok

  @doc false
  def trackable?(event),
    do: event not in @ignored_events and not String.ends_with?(event, ["_change", "validate"]) and event != ""

  defp action_name(event, params) do
    detail = is_map(params) && (params["intent"] || params["op"] || params["operation"])

    name = if is_binary(detail) and detail != "", do: event <> ":" <> detail, else: event
    String.slice(name, 0, 60)
  end

  @doc "The visible tab of a visit is still open: adds the time since the last beat (at most 90 s)."
  def heartbeat(visit_id) when is_binary(visit_id) do
    Repo.query!(
      """
      UPDATE demo_visits
         SET active_seconds = active_seconds + LEAST($2, GREATEST(0, EXTRACT(EPOCH FROM (now() - last_seen_at))))::int,
             last_seen_at = now()
       WHERE id = $1::text::uuid AND ended_at IS NULL
      """,
      [visit_id, @max_beat_seconds]
    )

    :ok
  end

  def heartbeat(_visit_id), do: :ok

  defp insert_event(visit_id, kind, name) do
    Repo.insert_all("demo_events", [
      %{
        id: Ecto.UUID.bingenerate(),
        visit_id: Ecto.UUID.dump!(visit_id),
        kind: kind,
        name: name,
        occurred_at: DateTime.utc_now()
      }
    ])
  end

  @doc false
  def normalize_path(path) do
    path
    |> to_string()
    |> String.split("?")
    |> hd()
    |> String.split("/")
    |> Enum.map_join("/", fn segment ->
      if segment =~ ~r/^[0-9a-f-]{8,}$/i or segment =~ ~r/^\d+$/ or String.length(segment) > 40,
        do: ":id",
        else: segment
    end)
    |> then(&if(&1 == "", do: "/", else: &1))
    |> String.slice(0, 120)
  end

  # -- dashboard -----------------------------------------------------------------------------------------------------

  @doc """
  Figures for the last `days` days (visits started in that window):
  `%{totals, daily, funnel, pages, actions, sources, devices, locales, live}`.
  """
  def dashboard(days \\ 30) do
    since = DateTime.add(DateTime.utc_now(), -days * 86_400, :second)

    %{
      days: days,
      totals: totals(since),
      daily: daily(since),
      funnel: funnel(since),
      pages: top_events(since, "page"),
      actions: top_events(since, "action"),
      sources: breakdown(since, :source),
      devices: breakdown(since, :device),
      locales: breakdown(since, :locale),
      live: %{
        active: ReviewRelay.DemoMode.Sandbox.active_count(),
        online: online_count(),
        pool: ReviewRelay.DemoMode.Sandbox.pool_count()
      }
    }
  end

  defp totals(since) do
    %{rows: [[visitors, avg_active, median_active, avg_pages, avg_actions, bounces]]} =
      Repo.query!(
        """
        SELECT count(*),
               COALESCE(avg(active_seconds), 0)::float,
               COALESCE(percentile_cont(0.5) WITHIN GROUP (ORDER BY active_seconds), 0)::float,
               COALESCE(avg(page_views), 0)::float,
               COALESCE(avg(actions), 0)::float,
               count(*) FILTER (WHERE active_seconds < $2 AND actions = 0)
          FROM demo_visits WHERE started_at >= $1
        """,
        [since, @bounce_seconds]
      )

    %{
      visitors: visitors,
      avg_active_seconds: round(avg_active),
      median_active_seconds: round(median_active),
      avg_page_views: Float.round(avg_pages, 1),
      avg_actions: Float.round(avg_actions, 1),
      bounce_rate: if(visitors > 0, do: round(bounces * 100 / visitors), else: 0)
    }
  end

  defp daily(since) do
    Repo.query!(
      """
      SELECT (started_at AT TIME ZONE 'UTC')::date AS day, count(*),
             COALESCE(percentile_cont(0.5) WITHIN GROUP (ORDER BY active_seconds), 0)::float,
             COALESCE(sum(actions), 0)::bigint
        FROM demo_visits WHERE started_at >= $1
       GROUP BY day ORDER BY day DESC
      """,
      [since]
    ).rows
    |> Enum.map(fn [day, visitors, median, actions] ->
      %{day: day, visitors: visitors, median_active_seconds: round(median), actions: actions}
    end)
  end

  defp funnel(since) do
    %{rows: [[started, explored, acted, ai_draft, published]]} =
      Repo.query!(
        """
        SELECT count(*),
               count(*) FILTER (WHERE v.page_views >= 3),
               count(*) FILTER (WHERE v.actions > 0),
               count(*) FILTER (WHERE EXISTS (SELECT 1 FROM demo_events e
                                               WHERE e.visit_id = v.id AND e.kind = 'action' AND e.name = 'compose:ai')),
               count(*) FILTER (WHERE EXISTS (SELECT 1 FROM demo_events e
                                               WHERE e.visit_id = v.id AND e.kind = 'action' AND e.name LIKE 'publish%'))
          FROM demo_visits v WHERE v.started_at >= $1
        """,
        [since]
      )

    [
      {:started, started},
      {:explored, explored},
      {:acted, acted},
      {:ai_draft, ai_draft},
      {:published, published}
    ]
  end

  defp top_events(since, kind) do
    Repo.all(
      from(e in "demo_events",
        where: e.kind == ^kind and e.occurred_at >= ^since,
        group_by: e.name,
        order_by: [desc: count(e.id), asc: e.name],
        limit: 15,
        select: {e.name, count(e.id), count(e.visit_id, :distinct)}
      )
    )
    |> Enum.map(fn {name, count, visitors} -> %{name: name, count: count, visitors: visitors} end)
  end

  defp breakdown(since, field) do
    base = from(v in "demo_visits", where: v.started_at >= ^since)

    query =
      case field do
        :source ->
          from(v in base,
            group_by: fragment("COALESCE(?, ?, '')", v.utm_source, v.referrer_host),
            select: {fragment("COALESCE(?, ?, '')", v.utm_source, v.referrer_host), count()}
          )

        :device ->
          from(v in base,
            group_by: fragment("COALESCE(?, '')", v.device),
            select: {fragment("COALESCE(?, '')", v.device), count()}
          )

        :locale ->
          from(v in base,
            group_by: fragment("COALESCE(?, '')", v.locale),
            select: {fragment("COALESCE(?, '')", v.locale), count()}
          )
      end

    query
    |> Repo.all()
    |> Enum.sort_by(fn {key, count} -> {-count, key} end)
    |> Enum.take(10)
    |> Enum.map(fn {key, count} -> %{key: key, count: count} end)
  end

  defp online_count do
    Repo.aggregate(
      from(v in "demo_visits",
        where: is_nil(v.ended_at) and v.last_seen_at >= ago(2, "minute"),
        select: 1
      ),
      :count
    )
  end

  # -- retention -----------------------------------------------------------------------------------------------------

  @doc "Deletes events older than 90 days. Returns the number deleted."
  def prune(now \\ DateTime.utc_now()) do
    cutoff = DateTime.add(now, -@event_retention_days * 86_400, :second)
    {count, _} = Repo.delete_all(from(e in "demo_events", where: e.occurred_at < ^cutoff))
    count
  end
end
