defmodule Revadra.Public.Contracts do
  @moduledoc """
  Modules of other areas used by the Public area, resolved at runtime. Defaults are the documented contract
  modules; tests replace single entries with `Application.put_env(:revadra, :public_contracts, %{...})` while the
  owning areas still ship stubs.
  """

  @defaults %{
    api_authenticator: Revadra.Auth.ApiTokens,
    analyst: Revadra.Insights.Analyst,
    publishing: Revadra.Reviews.Publishing,
    quality_gate: Revadra.Reviews.QualityGate,
    approval_policies: Revadra.Notifications.ApprovalPolicies
  }

  @doc "Module for `key` (see `@defaults`)."
  def get(key) when is_map_key(@defaults, key) do
    :revadra |> Application.get_env(:public_contracts, %{}) |> Map.get(key, Map.fetch!(@defaults, key))
  end

  def api_authenticator, do: get(:api_authenticator)
  def analyst, do: get(:analyst)
  def publishing, do: get(:publishing)
  def quality_gate, do: get(:quality_gate)
  def approval_policies, do: get(:approval_policies)
end
