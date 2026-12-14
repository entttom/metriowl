defmodule MetriOwl.Notifications.Delivery do
  @moduledoc """
  Delivery pass per tenant (owner: Notifications). Called every 15 s by the scheduler (`runDelivery` of
  src/worker.ts). Order: new-review, SLA and draft-ready notifications, webhook event bridge, email (20), Web Push
  and device push (30), refresh signals of the mobile apps (`DevicePush.process_signals/2`), Telegram (30), daily digests, and last the customer webhooks (25), because slow endpoints must not delay
  the team's own notifications. A failing step is logged and does not stop the following steps. In demo mode
  (`MetriOwl.DemoMode`) only the in-app steps run.
  """

  require Ash.Query
  require Logger

  alias MetriOwl.Notifications.{
    Collaboration,
    Data,
    DevicePush,
    DraftReady,
    EmailDelivery,
    Notification,
    ReviewAlerts,
    TelegramDelivery,
    TrendAlerts,
    Webhooks,
    WebPush
  }

  @doc """
  New-review/SLA/draft-ready notifications, webhook bridge, email, push, Telegram, digests, webhooks.
  Returns `{:ok, summary}`; `{:ok, %{skipped: :tenant_disabled}}` when the tenant is disabled or deleted.
  """
  def run_tenant(tenant_id) do
    if MetriOwl.Tenants.enabled(tenant_id) do
      in_app = [
        new_reviews: fn -> ReviewAlerts.process_new_reviews(tenant_id) end,
        sla: fn -> ReviewAlerts.process_sla(tenant_id) end,
        drafts: fn -> DraftReady.process(tenant_id) end
      ]

      outbound = [
        bridge: fn -> Webhooks.process_bridge(tenant_id) end,
        email: fn -> EmailDelivery.process_pending(tenant_id, 20) end,
        push: fn -> WebPush.process_pending(tenant_id, 30) end,
        signals: fn -> DevicePush.process_signals(tenant_id) end,
        telegram: fn -> TelegramDelivery.process_pending(tenant_id, 30) end,
        digests: fn -> EmailDelivery.process_digests(tenant_id) end,
        webhooks: fn -> Webhooks.process_deliveries(tenant_id, 25) end
      ]

      # Demo mode: only in-app notifications, nothing is sent.
      summary =
        (in_app ++ if(MetriOwl.DemoMode.outbound_allowed?(), do: outbound, else: []))
        |> Enum.reduce(%{}, fn {step, fun}, acc -> Map.put(acc, step, run_step(tenant_id, step, fun)) end)

      {:ok, summary}
    else
      {:ok, %{skipped: :tenant_disabled}}
    end
  end

  defp run_step(tenant_id, step, fun) do
    fun.()
  rescue
    error ->
      Logger.error("[worker:#{tenant_id}] delivery step #{step} failed: #{Exception.message(error)}")
      {:error, :failed}
  end

  @doc "Telegram notification for a newly polled review (used by the Reviews poller)."
  def notify_new_review(tenant_id, review), do: MetriOwl.Telegram.ReviewMessages.notify_review(tenant_id, review)

  @doc "Collaboration (Slack/Teams) notifications, every 5 minutes. Returns `{:ok, %{reviews, sent, failed}}`."
  def run_collaboration(tenant_id) do
    if MetriOwl.Tenants.enabled(tenant_id),
      do: {:ok, Collaboration.process_notifications(tenant_id, 20)},
      else: {:ok, %{skipped: :tenant_disabled}}
  end

  @doc "Trend alerts (processing pass). Returns `{:ok, %{generated: n}}`."
  def run_trend_alerts(tenant_id) do
    if MetriOwl.Tenants.enabled(tenant_id),
      do: {:ok, %{generated: TrendAlerts.process(tenant_id)}},
      else: {:ok, %{skipped: :tenant_disabled}}
  end

  @report_retention_days 30

  @doc "Removes reports read more than #{@report_retention_days} days ago (processing pass). Returns `{:ok, %{status}}`."
  def prune(tenant_id, now \\ DateTime.utc_now()) do
    cutoff = DateTime.add(now, -@report_retention_days, :day)

    result =
      Notification
      |> Ash.Query.filter(type == "report" and not is_nil(read_at) and read_at < ^cutoff)
      |> Ash.bulk_destroy(:destroy, %{}, Keyword.merge(Data.opts(tenant_id), strategy: [:atomic, :stream]))

    {:ok, %{status: result.status}}
  end
end
