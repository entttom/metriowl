defmodule MetriOwl.Public.Contracts do
  @moduledoc """
  Modules of other areas used by the Public area, resolved at runtime. Defaults are the real modules; tests
  replace single entries with `Application.put_env(:metriowl, :public_contracts, %{...})` (e.g. a store publish).
  """

  @defaults %{
    api_authenticator: MetriOwl.Auth.ApiTokens,
    analyst: MetriOwl.Insights.Analyst,
    publishing: MetriOwl.Reviews.Publishing,
    quality_gate: MetriOwl.Reviews.QualityGate,
    approval_policies: MetriOwl.Notifications.ApprovalPolicies,
    support_summary: MetriOwl.Support.Inbox
  }

  @doc "Module for `key` (see `@defaults`)."
  def get(key) when is_map_key(@defaults, key) do
    :metriowl |> Application.get_env(:public_contracts, %{}) |> Map.get(key, Map.fetch!(@defaults, key))
  end

  def api_authenticator, do: get(:api_authenticator)
  def analyst, do: get(:analyst)
  def publishing, do: get(:publishing)
  def quality_gate, do: get(:quality_gate)
  def approval_policies, do: get(:approval_policies)

  @doc """
  Support block of `GET /v1/home/summary`: a module with `home_summary(actor, app_id_or_nil)` returning
  `%{open: integer, unread: integer, top: [%{id, appId, preview, at}]}` (top: up to three newest unread
  conversations of accessible apps, without hidden content of blocked installations). The second argument may also
  be a list of app ids; `home_summary/3` with `limit:` changes the number of entries in `top`.
  """
  def support_summary, do: get(:support_summary)
end
