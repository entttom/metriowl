defmodule ReviewRelay.ProductAnalytics.FeatureState do
  @moduledoc """
  The `feature_state` event: an app reports the **complete** current state of its features for one installation,

      Aptabase.shared.trackEvent("feature_state", with: ["installation_id": id, "absences": 1, "expenses": 0])

  Every property except `installation_id` whose value is boolean-like (`true`/`false`, `1`/`0`, `"1"`/`"0"`,
  `"true"`/`"false"`, `"on"`/`"off"`, `"yes"`/`"no"`) is a feature flag; other values are ignored for the state (but
  kept on the event). The newest report per installation (client timestamp) **replaces** the stored state; a key that
  is missing in the newest report is *unknown* for that installation, not *off*. Integers 1/0 are recommended because
  every SDK sends them unchanged.
  """

  @event "feature_state"

  @doc "Name of the event that carries the complete feature state."
  def event_name, do: @event

  @doc "Feature flags of a `feature_state` event's props (map key → boolean)."
  @spec from_props(map()) :: %{String.t() => boolean()}
  def from_props(props) when is_map(props) do
    for {key, value} <- props, key != "installation_id", (flag = flag(value)) != nil, into: %{}, do: {key, flag}
  end

  def from_props(_), do: %{}

  @doc "Boolean value of a flag, or nil when the value is not boolean-like."
  @spec flag(term()) :: boolean() | nil
  def flag(true), do: true
  def flag(false), do: false
  def flag(1), do: true
  def flag(0), do: false
  def flag(+0.0), do: false
  def flag(1.0), do: true

  def flag(value) when is_binary(value) do
    case value |> String.trim() |> String.downcase() do
      v when v in ["1", "true", "on", "yes"] -> true
      v when v in ["0", "false", "off", "no"] -> false
      _ -> nil
    end
  end

  def flag(_), do: nil
end
