defmodule MetriOwl.ProductAnalytics.Payload do
  @moduledoc """
  Validation and normalisation of one Aptabase event (the wire format of the official SDKs, checked against their
  source: `aptabase-swift` `Event.swift`/`EventDispatcher.swift`, `aptabase-kotlin` `Aptabase.kt`):

      {"timestamp": "2026-11-21T10:15:00Z", "sessionId": "176372730012345678", "eventName": "app_started",
       "systemProps": {"isDebug": false, "locale": "de", "osName": "iOS", "osVersion": "26.1",
                       "appVersion": "2.4.0", "appBuildNumber": "240", "sdkVersion": "aptabase-swift@0.4.0",
                       "deviceModel": "iPhone17,3"},
       "props": {"installation_id": "9F0C…", "screen": "settings"}}

  Rules (a violation rejects the event; `reason/1` names it):

  * `eventName` 1–60 characters, no control characters.
  * `timestamp` ISO 8601 (the SDKs send `yyyy-MM-dd'T'HH:mm:ss'Z'`), at most 10 minutes in the future and at most
    7 days old (the SDKs only buffer in memory).
  * `sessionId` string (Swift: digits, Kotlin: UUID) or integer, 1–64 characters of `[A-Za-z0-9_-]`.
  * `systemProps` strings are truncated to the Aptabase limits (osName 30, osVersion 100, locale 10, appVersion 50,
    appBuildNumber 20, sdkVersion 40, deviceModel 100); `isDebug` must be a boolean to count as debug.
  * `props`: an object (or a JSON string of one, as the Aptabase server accepts), at most 50 entries; keys 1–50
    characters without control characters; values string (≤ 500 characters), number or boolean; `null` entries are
    dropped; nested objects and arrays are rejected; at most 8 KB encoded. Personal data in string values (e-mail
    and IP addresses, card and phone numbers, tokens) is replaced by `"[redacted]"` (`MetriOwl.ProductAnalytics.PII`).
  * `props.installation_id` (optional) is moved out of `props`: 8–64 characters of `[A-Za-z0-9_-]` (a UUID fits),
    anything else rejects the event.

  The result is a map with atom keys ready for `MetriOwl.ProductAnalytics.Ingest`.
  """

  @max_name 60
  @max_props 50
  @max_prop_key 50
  @max_prop_string 500
  @max_props_bytes 8192
  @future_s 600
  @past_s 7 * 86_400
  @system_limits [
    {"osName", :os_name, 30},
    {"osVersion", :os_version, 100},
    {"locale", :locale, 10},
    {"appVersion", :app_version, 50},
    {"appBuildNumber", :app_build, 20},
    {"sdkVersion", :sdk_version, 40},
    {"deviceModel", :device_model, 100},
    {"engineName", :engine_name, 40},
    {"engineVersion", :engine_version, 50}
  ]
  @installation ~r/^[A-Za-z0-9_-]{8,64}$/
  @session ~r/^[A-Za-z0-9_-]{1,64}$/
  @platforms %{
    "ios" => "ios",
    "ipados" => "ipados",
    "macos" => "macos",
    "android" => "android",
    "watchos" => "watchos",
    "tvos" => "tvos",
    "visionos" => "visionos",
    "windows" => "windows",
    "linux" => "linux",
    "ubuntu" => "linux",
    "debian" => "linux",
    "debian gnu/linux" => "linux",
    "fedora" => "linux",
    "fedora linux" => "linux",
    "arch linux" => "linux",
    "linux mint" => "linux",
    "manjaro" => "linux",
    "pop!_os" => "linux",
    "nixos" => "linux",
    "red hat enterprise linux" => "linux",
    "chrome os" => "linux"
  }

  @type event :: %{
          event_name: String.t(),
          event_at: DateTime.t(),
          day: Date.t(),
          session_id: String.t(),
          installation_id: String.t() | nil,
          is_debug: boolean(),
          platform: String.t(),
          app_version: String.t(),
          app_build: String.t(),
          os_name: String.t(),
          os_version: String.t(),
          locale: String.t(),
          device_model: String.t(),
          engine_name: String.t(),
          engine_version: String.t(),
          sdk_version: String.t(),
          props: map()
        }

  @doc "Name of the property that carries the pseudonymous installation id."
  def installation_prop, do: "installation_id"

  @doc """
  Normalises one raw event. `key_platform` is the platform of the app key (fallback when `osName` is unknown).
  `user_agent` is the request's User-Agent: an event without `osName` comes from the Aptabase web SDK, its OS and
  browser are taken from the User-Agent (`MetriOwl.ProductAnalytics.UserAgent`) and its platform is `web`.
  Returns `{:ok, event}` or `{:error, reason}` with a reason atom.
  """
  @spec normalize(term(), String.t(), DateTime.t(), String.t() | nil) :: {:ok, event()} | {:error, atom()}
  def normalize(raw, key_platform, now \\ DateTime.utc_now(), user_agent \\ nil)

  def normalize(raw, key_platform, now, user_agent) when is_map(raw) do
    system = if is_map(raw["systemProps"]), do: raw["systemProps"], else: %{}

    with {:ok, name} <- event_name(raw["eventName"]),
         {:ok, at} <- timestamp(raw["timestamp"], now),
         {:ok, session} <- session_id(raw["sessionId"]),
         {:ok, props} <- props(raw["props"]),
         {:ok, installation, props} <- installation(props) do
      sys = Map.new(@system_limits, fn {field, key, max} -> {key, text(system[field], max)} end)
      {sys, platform} = web(sys, key_platform, user_agent)

      {:ok,
       Map.merge(sys, %{
         event_name: name,
         event_at: at,
         day: DateTime.to_date(at),
         session_id: session,
         installation_id: installation,
         is_debug: system["isDebug"] == true,
         platform: platform,
         props: props
       })}
    end
  end

  def normalize(_raw, _key_platform, _now, _user_agent), do: {:error, :invalid_event}

  # The web SDK never sends osName (Aptabase treats such events as web events).
  defp web(%{os_name: ""} = sys, key_platform, user_agent) when is_binary(user_agent) and user_agent != "" do
    {os, os_version} = MetriOwl.ProductAnalytics.UserAgent.os(user_agent)
    {engine, engine_version} = MetriOwl.ProductAnalytics.UserAgent.browser(user_agent)

    sys = %{
      sys
      | os_name: String.slice(os, 0, 30),
        os_version: if(sys.os_version == "", do: String.slice(os_version, 0, 100), else: sys.os_version),
        engine_name: if(sys.engine_name == "", do: engine, else: sys.engine_name),
        engine_version: if(sys.engine_version == "", do: String.slice(engine_version, 0, 50), else: sys.engine_version)
    }

    {sys, if(key_platform in [nil, "other", "web"] or engine != "", do: "web", else: key_platform)}
  end

  defp web(%{os_name: ""} = sys, key_platform, _user_agent), do: {sys, key_platform || "other"}
  defp web(sys, key_platform, _user_agent), do: {sys, platform(sys.os_name, key_platform)}

  @doc "Human-readable English text of a rejection reason (API responses)."
  @spec reason(atom()) :: String.t()
  def reason(:invalid_event), do: "Each event must be a JSON object."
  def reason(:invalid_event_name), do: "eventName must be a string of 1 to 60 characters."
  def reason(:invalid_timestamp), do: "timestamp must be an ISO 8601 date-time."
  def reason(:timestamp_in_future), do: "timestamp is more than 10 minutes in the future."
  def reason(:timestamp_too_old), do: "timestamp is more than 7 days old."
  def reason(:invalid_session_id), do: "sessionId must be 1 to 64 characters of A-Z, a-z, 0-9, _ or -."
  def reason(:invalid_props), do: "props must be an object of at most 50 string, number or boolean values."
  def reason(:props_too_large), do: "props exceed 8 KB."
  def reason(:invalid_installation_id), do: "props.installation_id must be 8 to 64 characters of A-Z, a-z, 0-9, _ or -."
  def reason(other), do: to_string(other)

  # ------------------------------------------------------------------------------------------------ fields

  defp event_name(name) when is_binary(name) do
    name = String.trim(name)
    length = String.length(name)

    if length in 1..@max_name and not control?(name),
      do: {:ok, name},
      else: {:error, :invalid_event_name}
  end

  defp event_name(_), do: {:error, :invalid_event_name}

  defp timestamp(value, now) when is_binary(value) and byte_size(value) <= 40 do
    case DateTime.from_iso8601(value) do
      {:ok, at, _offset} ->
        diff = DateTime.diff(at, now, :second)

        cond do
          diff > @future_s -> {:error, :timestamp_in_future}
          diff < -@past_s -> {:error, :timestamp_too_old}
          true -> {:ok, DateTime.truncate(at, :microsecond)}
        end

      _ ->
        {:error, :invalid_timestamp}
    end
  end

  defp timestamp(_value, _now), do: {:error, :invalid_timestamp}

  defp session_id(value) when is_integer(value) and value >= 0, do: session_id(Integer.to_string(value))

  defp session_id(value) when is_binary(value) do
    value = value |> String.trim() |> String.downcase()
    if Regex.match?(@session, value), do: {:ok, value}, else: {:error, :invalid_session_id}
  end

  defp session_id(_), do: {:error, :invalid_session_id}

  defp props(nil), do: {:ok, %{}}

  defp props(value) when is_binary(value) do
    case Jason.decode(value) do
      {:ok, map} when is_map(map) -> props(map)
      _ -> {:error, :invalid_props}
    end
  end

  defp props(map) when is_map(map) and map_size(map) <= @max_props + 1 do
    map
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Enum.reduce_while({:ok, %{}}, fn {key, value}, {:ok, acc} ->
      case prop(key, value) do
        {:ok, key, value} -> {:cont, {:ok, Map.put(acc, key, value)}}
        :error -> {:halt, {:error, :invalid_props}}
      end
    end)
    |> case do
      {:ok, props} ->
        cond do
          map_size(Map.delete(props, installation_prop())) > @max_props -> {:error, :invalid_props}
          byte_size(Jason.encode!(props)) > @max_props_bytes -> {:error, :props_too_large}
          true -> {:ok, props}
        end

      error ->
        error
    end
  end

  defp props(_), do: {:error, :invalid_props}

  defp prop(key, value) when is_binary(key) do
    key = String.trim(key)

    cond do
      String.length(key) not in 1..@max_prop_key or control?(key) -> :error
      # PostgreSQL text and jsonb cannot hold NUL characters.
      is_binary(value) and String.contains?(value, <<0>>) -> :error
      is_boolean(value) or is_number(value) -> {:ok, key, value}
      is_binary(value) and String.length(value) <= @max_prop_string -> {:ok, key, redact(value)}
      true -> :error
    end
  end

  defp prop(_key, _value), do: :error

  defp redact(value), do: MetriOwl.ProductAnalytics.PII.clean(value, props: true)

  defp installation(props) do
    case Map.pop(props, installation_prop()) do
      {nil, props} ->
        {:ok, nil, props}

      {value, props} when is_binary(value) ->
        if Regex.match?(@installation, value),
          do: {:ok, String.downcase(value), props},
          else: {:error, :invalid_installation_id}

      {_other, _props} ->
        {:error, :invalid_installation_id}
    end
  end

  defp platform(os_name, key_platform) do
    Map.get(@platforms, String.downcase(os_name)) || key_platform || "other"
  end

  defp text(value, max) when is_binary(value),
    do: value |> String.replace(<<0>>, "") |> String.trim() |> String.slice(0, max)

  defp text(value, max) when is_number(value), do: value |> to_string() |> String.slice(0, max)
  defp text(_value, _max), do: ""

  defp control?(text), do: String.match?(text, ~r/[\x00-\x1F\x7F]/u)
end
