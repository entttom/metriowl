defmodule MetriOwl.Workers.SalesSync do
  @moduledoc """
  Sales analytics import of one tenant (queue `sales`, limit 2): Apple sales, subscription, finance and analytics
  reports, followed by insight detection and alerts (`MetriOwl.Sales.Sync.run_tenant/2`). Enqueued by
  `MetriOwl.Workers.Scheduler` about every 30 minutes, and on demand ("sync now", resync request).

  Unique per tenant while available, scheduled, executing or retryable, so a slow import never piles up and never runs
  twice at once. `max_attempts: 3`; rate limits and transient errors are handled inside the pass (`rate_limited_until`,
  next pass), the job itself is retried only for unexpected crashes. Args: `"tenant_id"`, optional `"force"` (default
  `false`). A disabled tenant cancels the job.

  **Snooze, never a tight loop:** while a source is rate limited the job `{:snooze, seconds}` until
  `rate_limited_until` (60 s to 1 h), and while a backfill is still running and made progress it comes back after 2
  minutes (`Sales.Sync.pass/2` decides). A snoozed job is `scheduled`, which is a unique state: the 30 minute scheduler
  tick cannot pile up behind it.

  **Requests are not lost to uniqueness:** `enqueue_now/2` brings a waiting job (snoozed or to be retried) forward to
  now. "Sync now" and resync also note the request with the source (`Sales.SyncRequest`): the waiting job then runs
  forced, and a pass that is already running is followed by another one.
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

  alias MetriOwl.Workers.TenantJob

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"tenant_id" => tenant_id} = args}) do
    TenantJob.with_enabled_tenant(tenant_id, fn tenant ->
      force? = Map.get(args, "force", false) == true

      result = MetriOwl.Sales.Sync.pass(tenant.id, force: force?)
      aso_metadata_sync(tenant.id)

      case result do
        %{snooze: seconds} when is_integer(seconds) -> {:snooze, seconds}
        _ -> :ok
      end
    end)
  end

  # ASO-Light store listings (read-only) are refreshed about once a day per tenant (in memory, so at most once more
  # after a restart); the sync never raises and does nothing in demo mode.
  @aso_interval_s 20 * 3600

  defp aso_metadata_sync(tenant_id) do
    key = {__MODULE__, :aso_metadata_synced_at, tenant_id}
    now = System.system_time(:second)

    if now - :persistent_term.get(key, 0) >= @aso_interval_s do
      :persistent_term.put(key, now)
      MetriOwl.ASO.MetadataSync.sync_tenant(tenant_id)
    end

    :ok
  end

  @doc "Job changeset for a tenant sync (`force: true` also processes sources that are not due yet)."
  @spec job(String.t(), boolean()) :: Ecto.Changeset.t()
  def job(tenant_id, force? \\ false), do: new(%{"tenant_id" => tenant_id, "force" => force?})

  @doc """
  Enqueues a sync right now. A unique conflict means a pass is already queued or running; a job that waits for a
  later time is brought forward.
  """
  @spec enqueue_now(String.t(), boolean()) :: {:ok, Oban.Job.t()} | {:error, term()}
  def enqueue_now(tenant_id, force? \\ true) do
    %{"tenant_id" => tenant_id, "force" => force?}
    |> new(replace: [scheduled: [:scheduled_at], retryable: [:scheduled_at]])
    |> Ecto.Changeset.put_change(:scheduled_at, DateTime.utc_now())
    |> Oban.insert()
  end
end
