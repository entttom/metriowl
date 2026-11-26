defmodule MetriOwl.Reviews.Deps do
  @moduledoc """
  Contract modules of other areas used by Reviews. Defaults are the real modules; tests can replace one with
  `Application.put_env(:metriowl, MetriOwl.Reviews.Deps, ai_drafts: MyFake)` (e.g. to avoid OpenAI calls).
  """

  def ai_drafts, do: impl(:ai_drafts, MetriOwl.AI.Drafts)
  def openai, do: impl(:openai, MetriOwl.AI.OpenAI)
  def analyst, do: impl(:analyst, MetriOwl.Insights.Analyst)
  def escalations, do: impl(:escalations, MetriOwl.Notifications.Escalations)
  def integrations, do: impl(:integrations, MetriOwl.Settings.Integrations)
  def handoffs, do: impl(:handoffs, MetriOwl.Public.Handoffs)
  def approval_policies, do: impl(:approval_policies, MetriOwl.Notifications.ApprovalPolicies)
  def notifications, do: impl(:notifications, MetriOwl.Notifications.Core)
  def delivery, do: impl(:delivery, MetriOwl.Notifications.Delivery)
  def intelligence, do: impl(:intelligence, MetriOwl.Intelligence.Context)

  defp impl(key, default) do
    :metriowl
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(key, default)
  end
end
