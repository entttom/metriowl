defmodule Revadra.Reviews.Deps do
  @moduledoc """
  Contract modules of other areas used by Reviews. Resolved at runtime so tests can replace an area that is still a
  stub in this worktree (`Application.put_env(:revadra, Revadra.Reviews.Deps, ai_drafts: MyFake)`), and so the code is
  written against the documented return values instead of the stubs' current `{:error, :not_implemented}`.
  """

  def ai_drafts, do: impl(:ai_drafts, Revadra.AI.Drafts)
  def openai, do: impl(:openai, Revadra.AI.OpenAI)
  def analyst, do: impl(:analyst, Revadra.Insights.Analyst)
  def escalations, do: impl(:escalations, Revadra.Notifications.Escalations)
  def integrations, do: impl(:integrations, Revadra.Settings.Integrations)
  def handoffs, do: impl(:handoffs, Revadra.Public.Handoffs)
  def approval_policies, do: impl(:approval_policies, Revadra.Notifications.ApprovalPolicies)
  def notifications, do: impl(:notifications, Revadra.Notifications.Core)
  def delivery, do: impl(:delivery, Revadra.Notifications.Delivery)
  def intelligence, do: impl(:intelligence, Revadra.Intelligence.Context)

  defp impl(key, default) do
    :revadra
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(key, default)
  end
end
