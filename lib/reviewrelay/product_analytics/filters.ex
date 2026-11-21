defmodule ReviewRelay.ProductAnalytics.Filters do
  @moduledoc """
  Filters of every product analytics read (dashboard, CSV, REST, MCP), parsed from URL/query parameters.

  * `range` – `1d`, `7d`, `30d` (default), `90d`, `180d`, `365d` or `custom` with `from`/`to` (ISO dates). A preset
    `Nd` is the N UTC days ending today (today included, still incomplete). At most 731 days.
  * `app` (one app id; `appId` in the API), `platform` (`ios`, `ipados`, `macos`, `android`, `watchos`, `tvos`,
    `visionos`, `other`), `version` (app version), `os` (OS name as sent by the SDK), `debug` (`1` includes events of
    debug builds, excluded by default).
  * `event`, `prop_key`, `prop_value` – event analysis only.

  All days are **UTC** days.
  """

  @presets %{"1d" => 1, "7d" => 7, "30d" => 30, "90d" => 90, "180d" => 180, "365d" => 365}
  @platforms ~w(ios ipados macos android watchos tvos visionos other)
  @max_days 731

  @type t :: %{
          range: String.t(),
          from: Date.t(),
          to: Date.t(),
          app_id: String.t() | nil,
          platform: String.t() | nil,
          version: String.t() | nil,
          os: String.t() | nil,
          debug: boolean(),
          event: String.t() | nil,
          prop_key: String.t() | nil,
          prop_value: String.t() | nil
        }

  def presets, do: ~w(1d 7d 30d 90d 180d 365d)
  def platforms, do: @platforms

  @doc "Today as a UTC date."
  def today, do: Date.utc_today()

  @doc "Parses parameters (string keys). Unknown or invalid values fall back to the defaults."
  @spec parse(map(), Date.t()) :: t()
  def parse(params, today \\ today()) when is_map(params) do
    {range, from, to} = range(params, today)

    %{
      range: range,
      from: from,
      to: to,
      app_id: text(params["app"] || params["appId"], 64),
      platform: if(params["platform"] in @platforms, do: params["platform"]),
      version: text(params["version"], 50),
      os: text(params["os"], 30),
      debug: params["debug"] in ["1", "true", true],
      event: text(params["event"], 60),
      prop_key: text(params["prop_key"] || params["propKey"], 50),
      prop_value: text(params["prop_value"] || params["propValue"], 500)
    }
  end

  defp range(params, today) do
    case Map.get(@presets, params["range"]) do
      nil -> custom(params, today)
      days -> {params["range"], Date.add(today, 1 - days), today}
    end
  end

  defp custom(params, today) do
    with "custom" <- params["range"] || (params["from"] && "custom"),
         {:ok, from} <- date(params["from"]),
         {:ok, to} <- date(params["to"]),
         to = if(Date.compare(to, today) == :gt, do: today, else: to),
         true <- Date.compare(from, to) != :gt,
         true <- Date.diff(to, from) < @max_days do
      {"custom", from, to}
    else
      _ -> {"30d", Date.add(today, -29), today}
    end
  end

  defp date(value) when is_binary(value), do: Date.from_iso8601(String.slice(value, 0, 10))
  defp date(_), do: :error

  defp text(value, max) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      text -> if String.length(text) <= max, do: text
    end
  end

  defp text(_value, _max), do: nil

  @doc "Number of days of the range."
  def days(%{from: from, to: to}), do: Date.diff(to, from) + 1

  @doc "The same filters for the period of equal length right before the range."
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
      "app" => filters.app_id,
      "platform" => filters.platform,
      "version" => filters.version,
      "os" => filters.os,
      "debug" => if(filters.debug, do: "1"),
      "event" => filters.event,
      "prop_key" => filters.prop_key,
      "prop_value" => filters.prop_value
    })
    |> Map.drop(drop)
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Map.new()
  end
end
