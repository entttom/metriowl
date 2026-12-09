defmodule MetriOwl.Workers.SupportKnownIssues do
  @moduledoc """
  Closing messages for conversations linked with known issues (queue `processing`): when a known issue is fixed, the
  linked conversations (with the closing message switched on) get the message of the system
  (`MetriOwl.Support.KnownIssues.reconcile/1`). Enqueued every minute per tenant by `MetriOwl.Workers.Scheduler`;
  unique per tenant while queued or running. The job reads the state of the known issues, so an event that was missed
  (restart, failed delivery) is caught up by the next run. A disabled tenant cancels the job.
  """
  use Oban.Worker,
    queue: :processing,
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
      MetriOwl.Support.KnownIssues.reconcile(tenant.id)
      :ok
    end)
  end
end
