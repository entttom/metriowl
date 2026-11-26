defmodule MetriOwl.ProductAnalytics.Filters do
  @moduledoc """
  Filters of every product analytics read (dashboard, CSV, REST, MCP), parsed from URL/query parameters.

  * `range` – presets as in Aptabase: `24h`, `48h` (rolling, by the hour), `today`, `yesterday`, `7d`, `14d`, `30d`
    (default), `month` (this calendar month), `last_month`, `90d`, `180d`, `365d`, `all` (from the first day with
    data, see `resolve_all/2`) or `custom` with `from`/`to` (ISO dates). `1d` is an alias of `today`. A preset `Nd` is
    the N UTC days ending today (today included, still incomplete). At most 731 days, `all` at most 3650.
  * `g` – granularity of time series: `hour`, `day`, `week`, `month`; default from the length of the range (hour up
    to 2 days, day up to 92 days, week up to 366 days, month beyond). Hours exist only in the raw data period.
  * `app` (one app id; `appId` in the API), `platform`, `version` (app version), `os` (OS name as sent by the SDK),
    `debug` (`1` includes events of debug builds, `only` shows only them; excluded by default).
  * Dashboard-wide filters (raw data only): `event_name` (only events of this name, i.e. sessions/installations/users
    that sent it), `device` (device model), `country` (ISO code), `region`, `browser` (engine name).
  * `event`, `prop_key`, `prop_value` – the event selected in the event analysis.

  All days are **UTC** days.
  """

  @day_presets %{
    "1d" => 1,
    "today" => 1,
    "7d" => 7,
    "14d" => 14,
    "30d" => 30,
    "90d" => 90,
    "180d" => 180,
    "365d" => 365
  }
  @hour_presets %{"24h" => 24, "48h" => 48}
  @platforms ~w(ios ipados macos android watchos tvos visionos web windows linux other)
  @granularities ~w(hour day week month)
  @max_days 731
  @max_all_days 3650

  @type granularity :: :hour | :day | :week | :month

  @type t :: %{
          range: String.t(),
          from: Date.t(),
          to: Date.t(),
          from_at: NaiveDateTime.t() | nil,
          to_at: NaiveDateTime.t() | nil,
          granularity: granularity(),
          granularity_param: String.t() | nil,
          app_id: String.t() | nil,
          platform: String.t() | nil,
          version: String.t() | nil,
          os: String.t() | nil,
          debug: boolean(),
          debug_only: boolean(),
          event_name: String.t() | nil,
          device: String.t() | nil,
          country: String.t() | nil,
          region: String.t() | nil,
          browser: String.t() | nil,
          event: String.t() | nil,
          prop_key: String.t() | nil,
          prop_value: String.t() | nil
        }

  @doc "Range presets in display order."
  def presets, do: ~w(24h today yesterday 7d 14d 30d month last_month 90d 180d 365d all)
  def platforms, do: @platforms
  def granularities, do: @granularities

  @doc "Today as a UTC date."
  def today, do: Date.utc_today()

  @doc """
  Parses parameters (string keys). Unknown or invalid values fall back to the defaults. `today` is the UTC date the
  presets end with; `now` (defaults to the current time on that day) anchors `24h`/`48h`.
  """
  @spec parse(map(), Date.t(), NaiveDateTime.t() | nil) :: t()
  def parse(params, today \\ today(), now \\ nil) when is_map(params) do
    now = now || default_now(today)
    {range, from, to, from_at} = range(params, today, now)
    debug = params["debug"]

    filters = %{
      range: range,
      from: from,
      to: to,
      from_at: from_at,
      to_at: nil,
      granularity: :day,
      granularity_param: if(params["g"] in @granularities, do: params["g"]),
      app_id: text(params["app"] || params["appId"], 64),
      platform: if(params["platform"] in @platforms, do: params["platform"]),
      version: text(params["version"], 50),
      os: text(params["os"], 30),
      debug: debug in ["1", "true", true, "only"],
      debug_only: debug == "only",
      event_name: text(params["event_name"] || params["eventName"], 60),
      device: text(params["device"], 100),
      country: country(params["country"]),
      region: text(params["region"], 100),
      browser: text(params["browser"], 40),
      event: text(params["event"], 60),
      prop_key: text(params["prop_key"] || params["propKey"], 50),
      prop_value: text(params["prop_value"] || params["propValue"], 500)
    }

    %{filters | granularity: granularity(filters)}
  end

  defp default_now(today) do
    if Date.compare(today, Date.utc_today()) == :eq,
      do: NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second),
      else: NaiveDateTime.new!(today, ~T[23:59:59])
  end

  defp range(params, today, now) do
    preset = params["range"]

    cond do
      days = Map.get(@day_presets, preset) ->
        {if(preset == "1d", do: "today", else: preset), Date.add(today, 1 - days), today, nil}

      hours = Map.get(@hour_presets, preset) ->
        start = now |> Map.merge(%{minute: 0, second: 0, microsecond: {0, 0}}) |> NaiveDateTime.add(-(hours - 1) * 3600)
        {preset, NaiveDateTime.to_date(start), today, start}

      preset == "yesterday" ->
        {preset, Date.add(today, -1), Date.add(today, -1), nil}

      preset == "month" ->
        {preset, Date.beginning_of_month(today), today, nil}

      preset == "last_month" ->
        last = today |> Date.beginning_of_month() |> Date.add(-1)
        {preset, Date.beginning_of_month(last), last, nil}

      preset == "all" ->
        {preset, Date.add(today, 1 - @max_all_days), today, nil}

      true ->
        custom(params, today)
    end
  end

  defp custom(params, today) do
    with "custom" <- params["range"] || (params["from"] && "custom"),
         {:ok, from} <- date(params["from"]),
         {:ok, to} <- date(params["to"]),
         to = if(Date.compare(to, today) == :gt, do: today, else: to),
         true <- Date.compare(from, to) != :gt,
         true <- Date.diff(to, from) < @max_days do
      {"custom", from, to, nil}
    else
      _ -> {"30d", Date.add(today, -29), today, nil}
    end
  end

  @doc "Granularity for the filters: the `g` parameter if allowed, else by the length of the range."
  @spec granularity(map()) :: granularity()
  def granularity(%{granularity_param: g} = filters) when is_binary(g) do
    if g == "hour" and days(filters) > 7,
      do: granularity(Map.delete(filters, :granularity_param)),
      else: String.to_existing_atom(g)
  end

  def granularity(%{from_at: %NaiveDateTime{}}), do: :hour
  def granularity(filters), do: auto_granularity(filters)

  defp auto_granularity(filters) do
    n = days(filters)

    cond do
      n <= 2 -> :hour
      n <= 92 -> :day
      n <= 366 -> :week
      true -> :month
    end
  end

  @doc """
  Replaces the start of an `all` range by the first day with data (`first_day`, nil = no data: the last 30 days).
  Other ranges are returned unchanged.
  """
  def resolve_all(%{range: "all", to: to} = filters, first_day) do
    from =
      case first_day do
        %Date{} = day -> Enum.min([Enum.max([day, Date.add(to, 1 - @max_all_days)], Date), to], Date)
        _ -> Date.add(to, -29)
      end

    filters = %{filters | from: from}
    %{filters | granularity: granularity(filters)}
  end

  def resolve_all(filters, _first_day), do: filters

  @doc "True when a filter is set that only raw events can answer (the daily aggregates do not carry it)."
  def raw_only?(filters) do
    Enum.any?([:from_at, :to_at, :event_name, :device, :country, :region, :browser], &(Map.get(filters, &1) != nil))
  end

  defp country(value) when is_binary(value) do
    value = value |> String.trim() |> String.upcase()
    if Regex.match?(~r/^[A-Z]{2}$/, value), do: value
  end

  defp country(_), do: nil

  defp date(value) when is_binary(value), do: Date.from_iso8601(String.slice(value, 0, 10))
  defp date(_), do: :error

  # Invalid UTF-8 and NUL characters would break the JSON parameter of the queries.
  defp text(value, max) when is_binary(value) do
    case String.valid?(value) and not String.contains?(value, <<0>>) and String.trim(value) do
      false -> nil
      "" -> nil
      text -> if String.length(text) <= max, do: text
    end
  end

  defp text(_value, _max), do: nil

  @doc "Number of days of the range."
  def days(%{from: from, to: to}), do: Date.diff(to, from) + 1

  @doc """
  The same filters for the period of equal length right before the range (calendar months for `month` and
  `last_month`, the hours before for `24h`/`48h`).
  """
  def previous(%{range: "month", from: from} = filters) do
    start = from |> Date.add(-1) |> Date.beginning_of_month()
    stop = Enum.min([Date.add(start, days(filters) - 1), Date.end_of_month(start)], Date)
    %{filters | from: start, to: stop}
  end

  def previous(%{range: "last_month", from: from} = filters) do
    start = from |> Date.add(-1) |> Date.beginning_of_month()
    %{filters | from: start, to: Date.end_of_month(start)}
  end

  def previous(%{from_at: %NaiveDateTime{} = from_at} = filters) do
    hours = Map.fetch!(@hour_presets, filters.range)
    start = NaiveDateTime.add(from_at, -hours * 3600)
    %{filters | from: NaiveDateTime.to_date(start), to: NaiveDateTime.to_date(from_at), from_at: start, to_at: from_at}
  end

  def previous(%{from: from} = filters) do
    n = days(filters)
    %{filters | from: Date.add(from, -n), to: Date.add(from, -1)}
  end

  @doc "Query parameters of the filters (for links); `drop` removes keys."
  @spec to_query(t(), [String.t()]) :: map()
  def to_query(filters, drop \\ []) do
    base =
      if filters.range == "custom",
        do: %{"range" => "custom", "from" => Date.to_iso8601(filters.from), "to" => Date.to_iso8601(filters.to)},
        else: %{"range" => filters.range}

    base
    |> Map.merge(%{
      "g" => Map.get(filters, :granularity_param),
      "app" => filters.app_id,
      "platform" => filters.platform,
      "version" => filters.version,
      "os" => filters.os,
      "debug" => debug_param(filters),
      "event_name" => Map.get(filters, :event_name),
      "device" => Map.get(filters, :device),
      "country" => Map.get(filters, :country),
      "region" => Map.get(filters, :region),
      "browser" => Map.get(filters, :browser),
      "event" => filters.event,
      "prop_key" => filters.prop_key,
      "prop_value" => filters.prop_value
    })
    |> Map.drop(drop)
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Map.new()
  end

  defp debug_param(%{debug_only: true}), do: "only"
  defp debug_param(%{debug: true}), do: "1"
  defp debug_param(_filters), do: nil

  @doc ~S|Debug mode of the filters: `"exclude"`, `"include"` or `"only"`.|
  def debug_mode(filters) do
    cond do
      Map.get(filters, :debug_only) -> "only"
      Map.get(filters, :debug) -> "include"
      true -> "exclude"
    end
  end
end
