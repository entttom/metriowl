defmodule MetriOwl.Workers.SupportMaintenance do
  @moduledoc """
  Support maintenance of one tenant (queue `maintenance`): retention of conversations and registrations and the sweep
  of orphaned attachment files (`MetriOwl.Support.Retention.run/2`). Enqueued hourly by `MetriOwl.Workers.Scheduler`;
  unique per tenant while queued or running. A disabled tenant cancels the job.
  """
  use Oban.Worker,
    queue: :maintenance,
    max_attempts: 3,
    unique: [
      fields: [:worker, :args],
      keys: [:tenant_id],
      states: [:available, :scheduled, :executing, :retryable],
      period: :infinity
    ]

  alias MetriOwl.Workers.TenantJob

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"tenant_id" => tenant_id}}) do
    TenantJob.with_enabled_tenant(tenant_id, fn tenant ->
      MetriOwl.Support.Retention.run(tenant.id)
      :ok
    end)
  end
end
