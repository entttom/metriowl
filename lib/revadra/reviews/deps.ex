defmodule Revadra.Reviews.Deps do
  @moduledoc """
  Contract modules of other areas used by Reviews. Defaults are the real modules; tests can replace one with
  `Application.put_env(:revadra, Revadra.Reviews.Deps, ai_drafts: MyFake)` (e.g. to avoid OpenAI calls).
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
