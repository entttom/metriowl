defmodule MetriOwl.ProductAnalytics.SQLMacros do
  @moduledoc """
  The SQL helpers of the read model. Statements are always literals at the call site (module attributes and string
  literals joined at compile time, never input); every value goes in as a `$n` parameter.

  The common event filter (`event_filter/0`) expects the parameters `$1` app ids (`text[]` or NULL = all apps of the
  tenant), `$2`/`$3` first/last UTC day, `$4` platform, `$5` app version, `$6` OS name (each NULL = any) and `$7` a
  JSON object with the remaining filters (`filter_params/4`):

  * `debug` – `"exclude"`, `"include"` or `"only"` (events of debug builds)
  * `from_at`/`to_at` – client timestamps bounding the range within its days (rolling `24h`/`48h`)
  * `event`, `device`, `country`, `region`, `browser` – dashboard-wide filters (NULL = any)
  * `extra` – `"1"` when any filter is set that the daily aggregates cannot answer; aggregate queries then return
    nothing (`rollup_ok/0`)
  """

  @x "$7::jsonb"

  @event_filter """
  ($1::text[] IS NULL OR e.app_id = ANY($1::text[])) AND e.day BETWEEN $2::date AND $3::date
  AND ($4::text IS NULL OR e.platform = $4::text) AND ($5::text IS NULL OR e.app_version = $5::text)
  AND ($6::text IS NULL OR e.os_name = $6::text)
  AND ((#{@x}->>'debug') = 'include' OR e.is_debug = ((#{@x}->>'debug') = 'only'))
  AND (#{@x}->>'from_at' IS NULL OR e.event_at >= (#{@x}->>'from_at')::timestamp)
  AND (#{@x}->>'to_at' IS NULL OR e.event_at < (#{@x}->>'to_at')::timestamp)
  AND (#{@x}->>'event' IS NULL OR e.event_name = #{@x}->>'event')
  AND (#{@x}->>'device' IS NULL OR e.device_model = #{@x}->>'device')
  AND (#{@x}->>'country' IS NULL OR e.country_code = #{@x}->>'country')
  AND (#{@x}->>'region' IS NULL OR e.region_name = #{@x}->>'region')
  AND (#{@x}->>'browser' IS NULL OR e.engine_name = #{@x}->>'browser')
  """

  @debug_r "((#{@x}->>'debug') = 'include' OR r.is_debug = ((#{@x}->>'debug') = 'only'))"
  @debug_i "((#{@x}->>'debug') = 'include' OR i.is_debug = ((#{@x}->>'debug') = 'only'))"
  @rollup_ok "(#{@x}->>'extra') IS NULL"

  # Installations of the scope (alias `i`) that, with dashboard-wide filters, sent a matching event in the range.
  @installation_filter """
                       ($1::text[] IS NULL OR i.app_id = ANY($1::text[]))
                       AND ($4::text IS NULL OR i.platform = $4::text) AND ($5::text IS NULL OR i.first_version = $5::text)
                       AND ($6::text IS NULL OR i.os_name = $6::text)
                       AND ((#{@x}->>'debug') = 'include' OR i.is_debug = ((#{@x}->>'debug') = 'only'))
                       AND (#{@x}->>'from_at' IS NULL OR i.first_seen_at >= (#{@x}->>'from_at')::timestamp)
                       AND ((#{@x}->>'extra') IS NULL OR EXISTS (
                         SELECT 1 FROM pa_events e WHERE e.app_id = i.app_id AND e.installation_id = i.installation_id AND
                       """ <>
                         @event_filter <> "))"

  @doc false
  def event_filter, do: @event_filter
  @doc false
  def debug_rollup, do: @debug_r
  @doc false
  def debug_installation, do: @debug_i
  @doc false
  def rollup_ok, do: @rollup_ok
  @doc false
  def installation_filter, do: @installation_filter

  @doc "Runs a literal statement and returns rows as string-keyed maps."
  defmacro sql(statement, params) do
    quote do
      unquote(statement)
      |> then(&MetriOwl.Repo.query!(&1, unquote(params), timeout: :timer.seconds(60)))
      |> MetriOwl.Insights.SQL.rows()
    end
  end

  @doc "The seven parameters of `event_filter/0`."
  def filter_params(scope, filters, from, to),
    do: [scope, from, to, filters.platform, filters.version, filters.os, extra(filters)]

  @doc "The JSON object of `$7`."
  def extra(filters) do
    from_at = Map.get(filters, :from_at)
    to_at = Map.get(filters, :to_at)

    x = %{
      "debug" => MetriOwl.ProductAnalytics.Filters.debug_mode(filters),
      "from_at" => if(from_at, do: NaiveDateTime.to_iso8601(from_at)),
      "to_at" => if(to_at, do: NaiveDateTime.to_iso8601(to_at)),
      "event" => Map.get(filters, :event_name),
      "device" => Map.get(filters, :device),
      "country" => Map.get(filters, :country),
      "region" => Map.get(filters, :region),
      "browser" => Map.get(filters, :browser)
    }

    Map.put(x, "extra", if(MetriOwl.ProductAnalytics.Filters.raw_only?(filters), do: "1"))
  end
end
