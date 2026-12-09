defmodule MetriOwl.Support.Diagnostics do
  @moduledoc """
  Diagnostic context of a message (design 7 of `add-in-app-support`). The app only sends identifiers
  (`session_id`, `diagnostics_consent`, optionally `app_state`); the server builds the snapshot and stores it with the
  message, so it stays visible after old events were deleted.

  * Without consent: only `platform` and `app_version` (the version the usage analytics know for the installation,
    else the one the app sent).
  * With consent: `MetriOwl.ProductAnalytics.Signals.installation_context/5` (version, build, platform, OS, feature
    state, the names of the last events of the session, the last errors of the installation).
  * `app_state` (consent only): a JSON object of at most #{16_384} bytes. Texts go through `MetriOwl.ProductAnalytics.PII`
    (e-mail addresses, phone numbers, card numbers, IP addresses, tokens), depth, keys per object and list length are
    bounded. A state over the limit (or not an object) is dropped and `app_state_discarded: true` is noted in the
    snapshot.
  """

  alias MetriOwl.ProductAnalytics.{PII, Signals}

  @max_state_bytes 16_384
  @max_depth 6
  @max_keys 50
  @max_list 50
  @max_string 500
  @max_key 64

  @doc "Limit of the app state in bytes (serialized JSON)."
  def max_state_bytes, do: @max_state_bytes

  @doc """
  `{diagnostics, app_state}` for a message of `installation` (a `SupportInstallation`). `params`: `"diagnostics_consent"`,
  `"session_id"`, `"app_state"`, `"app_version"`.
  """
  @spec build(String.t(), struct(), map()) :: {map(), map()}
  def build(tenant_id, installation, params) do
    if consent?(params["diagnostics_consent"]) do
      full(tenant_id, installation, params)
    else
      {minimal(tenant_id, installation, params), %{}}
    end
  end

  defp minimal(tenant_id, installation, params) do
    version =
      case Signals.installation_context(tenant_id, installation.app_id, installation.installation_id, nil,
             events: 0,
             errors: 0
           ) do
        %{app_version: version} when is_binary(version) and version != "" -> version
        _ -> clean_text(params["app_version"], 40)
      end

    %{"platform" => installation.platform, "app_version" => version}
  end

  defp full(tenant_id, installation, params) do
    session = params["session_id"] |> clean_text(100)

    snapshot =
      case Signals.installation_context(tenant_id, installation.app_id, installation.installation_id, session) do
        nil -> minimal(tenant_id, installation, params)
        context -> json_safe(context)
      end

    case state(params["app_state"]) do
      :none -> {snapshot, %{}}
      {:ok, state} -> {snapshot, state}
      :discarded -> {Map.put(snapshot, "app_state_discarded", true), %{}}
    end
  end

  defp consent?(value), do: value in [true, "true", "1", 1, "yes"]

  # ------------------------------------------------------------------------------------------------ app state

  @doc "The masked app state: `{:ok, map}`, `:none` (nothing sent) or `:discarded` (too large or not an object)."
  @spec state(term()) :: {:ok, map()} | :none | :discarded
  def state(nil), do: :none
  def state(""), do: :none

  def state(value) when is_binary(value) do
    if byte_size(value) > @max_state_bytes do
      :discarded
    else
      case Jason.decode(value) do
        {:ok, decoded} -> state(decoded)
        _ -> :discarded
      end
    end
  end

  def state(value) when is_map(value) do
    case Jason.encode(value) do
      {:ok, json} when byte_size(json) <= @max_state_bytes -> {:ok, mask(value, 1)}
      _ -> :discarded
    end
  end

  def state(_), do: :discarded

  defp mask(map, depth) when is_map(map) and depth <= @max_depth do
    map
    |> Enum.take(@max_keys)
    |> Map.new(fn {key, value} -> {mask_key(key), mask(value, depth + 1)} end)
  end

  defp mask(list, depth) when is_list(list) and depth <= @max_depth,
    do: list |> Enum.take(@max_list) |> Enum.map(&mask(&1, depth + 1))

  defp mask(text, _depth) when is_binary(text), do: text |> PII.clean() |> String.slice(0, @max_string)
  defp mask(value, _depth) when is_number(value) or is_boolean(value) or is_nil(value), do: value
  defp mask(_too_deep_or_other, _depth), do: nil

  defp mask_key(key), do: key |> to_string() |> PII.clean() |> String.slice(0, @max_key)

  # ---------------------------------------------------------------------------------------------------- helpers

  defp clean_text(value, max) when is_binary(value),
    do: value |> String.replace(<<0>>, "") |> String.trim() |> String.slice(0, max)

  defp clean_text(_value, _max), do: ""

  # JSON round trip: the stored snapshot has string keys and ISO 8601 timestamps, like it will read back.
  defp json_safe(term), do: term |> Jason.encode!() |> Jason.decode!()
end
