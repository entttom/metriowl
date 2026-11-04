defmodule ReviewRelay.Workers.SalesSync do
  @moduledoc """
  Sales analytics import of one tenant (queue `sales`, limit 2): Apple sales, subscription, finance and analytics
  reports, followed by insight detection and alerts (`ReviewRelay.Sales.Sync.run_tenant/2`). Enqueued by
  `ReviewRelay.Workers.Scheduler` about every 30 minutes, and on demand ("sync now", resync request).

  Unique per tenant while available, scheduled, executing or retryable, so a slow import never piles up and never runs
  twice at once. `max_attempts: 3`; rate limits and transient errors are handled inside the pass (`rate_limited_until`,
  next pass), the job itself is retried only for unexpected crashes. Args: `"tenant_id"`, optional `"force"` (default
  `false`). A disabled tenant cancels the job.
  """
  use Oban.Worker,
    queue: :sales,
    max_attempts: 3,
    unique: [
      fields: [:args],
      keys: [:tenant_id],
      states: [:available, :scheduled, :executing, :retryable],
      period: :infinity
    ]

  alias ReviewRelay.Workers.TenantJob

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"tenant_id" => tenant_id} = args}) do
    TenantJob.with_enabled_tenant(tenant_id, fn tenant ->
      force? = Map.get(args, "force", false) == true
      ReviewRelay.Sales.Sync.run_tenant(tenant.id, force: force?)
      :ok
    end)
  end

  @doc "Job changeset for a tenant sync (`force: true` also processes sources that are not due yet)."
  @spec job(String.t(), boolean()) :: Ecto.Changeset.t()
  def job(tenant_id, force? \\ false), do: new(%{"tenant_id" => tenant_id, "force" => force?})

  @doc "Enqueues a sync right now; a unique conflict means a pass is already queued or running."
  @spec enqueue_now(String.t(), boolean()) :: {:ok, Oban.Job.t()} | {:error, term()}
  def enqueue_now(tenant_id, force? \\ true), do: tenant_id |> job(force?) |> Oban.insert()
end
