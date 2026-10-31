defmodule Revadra.Notifications.Delivery do
  @moduledoc """
  Delivery pass per tenant (owner: Notifications). Called every 15 s by the scheduler.

  Contract stub created by the foundation (phase 1). The owning area replaces the bodies; other areas only call
  the documented functions.
  """

  @doc "New-review/SLA/draft-ready notifications, webhook bridge, email, push, Telegram, digests, webhooks."
  def run_tenant(_tenant_id), do: {:ok, %{}}

  @doc "Telegram notification for a newly polled review (used by the Reviews poller)."
  def notify_new_review(_tenant_id, _review), do: :ok

  @doc "Collaboration (Slack/Teams) notifications, every 5 minutes."
  def run_collaboration(_tenant_id), do: {:ok, %{}}

  @doc "Trend alerts (processing pass)."
  def run_trend_alerts(_tenant_id), do: {:ok, %{}}
end
