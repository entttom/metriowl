defmodule ReviewRelay.Reviews.Deps do
  @moduledoc """
  Contract modules of other areas used by Reviews. Defaults are the real modules; tests can replace one with
  `Application.put_env(:reviewrelay, ReviewRelay.Reviews.Deps, ai_drafts: MyFake)` (e.g. to avoid OpenAI calls).
  """

  def ai_drafts, do: impl(:ai_drafts, ReviewRelay.AI.Drafts)
  def openai, do: impl(:openai, ReviewRelay.AI.OpenAI)
  def analyst, do: impl(:analyst, ReviewRelay.Insights.Analyst)
  def escalations, do: impl(:escalations, ReviewRelay.Notifications.Escalations)
  def integrations, do: impl(:integrations, ReviewRelay.Settings.Integrations)
  def handoffs, do: impl(:handoffs, ReviewRelay.Public.Handoffs)
  def approval_policies, do: impl(:approval_policies, ReviewRelay.Notifications.ApprovalPolicies)
  def notifications, do: impl(:notifications, ReviewRelay.Notifications.Core)
  def delivery, do: impl(:delivery, ReviewRelay.Notifications.Delivery)
  def intelligence, do: impl(:intelligence, ReviewRelay.Intelligence.Context)

  defp impl(key, default) do
    :reviewrelay
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(key, default)
  end
end
