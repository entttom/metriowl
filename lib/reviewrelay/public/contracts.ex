defmodule ReviewRelay.Public.Contracts do
  @moduledoc """
  Modules of other areas used by the Public area, resolved at runtime. Defaults are the real modules; tests
  replace single entries with `Application.put_env(:reviewrelay, :public_contracts, %{...})` (e.g. a store publish).
  """

  @defaults %{
    api_authenticator: ReviewRelay.Auth.ApiTokens,
    analyst: ReviewRelay.Insights.Analyst,
    publishing: ReviewRelay.Reviews.Publishing,
    quality_gate: ReviewRelay.Reviews.QualityGate,
    approval_policies: ReviewRelay.Notifications.ApprovalPolicies
  }

  @doc "Module for `key` (see `@defaults`)."
  def get(key) when is_map_key(@defaults, key) do
    :reviewrelay |> Application.get_env(:public_contracts, %{}) |> Map.get(key, Map.fetch!(@defaults, key))
  end

  def api_authenticator, do: get(:api_authenticator)
  def analyst, do: get(:analyst)
  def publishing, do: get(:publishing)
  def quality_gate, do: get(:quality_gate)
  def approval_policies, do: get(:approval_policies)
end
