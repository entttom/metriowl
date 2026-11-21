defmodule ReviewRelay.Workers.ProductAnalyticsMaintenance do
  @moduledoc """
  Product analytics maintenance of one tenant (queue `maintenance`): key expiry, daily aggregates, feature snapshot,
  retention cohorts and deletion after the retention periods (`ReviewRelay.ProductAnalytics.Maintenance.run/2`).
  Enqueued hourly by `ReviewRelay.Workers.Scheduler`; unique per tenant while queued or running. A disabled tenant
  cancels the job. Ingestion itself never waits for this job.
  """
  use Oban.Worker,
    queue: :maintenance,
    max_attempts: 3,
    unique: [
      fields: [:args],
      keys: [:tenant_id],
      states: [:available, :scheduled, :executing, :retryable],
      period: :infinity
    ]

  alias ReviewRelay.Workers.TenantJob

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"tenant_id" => tenant_id}}) do
    TenantJob.with_enabled_tenant(tenant_id, fn tenant ->
      ReviewRelay.ProductAnalytics.Maintenance.run(tenant.id)
      :ok
    end)
  end
end
