defmodule ReviewRelay.Workers.StorePoll do
  @moduledoc """
  Store poll of one tenant when the runtime poll interval is due (App Store, Google Play, version mapping; release
  notes every 6 h), followed by the processing pass so new reviews are triaged right away.
  Also enqueued by "poll now" buttons.
  """
  use Oban.Worker,
    queue: :polling,
    max_attempts: 1,
    unique: [keys: [:tenant_id], states: [:available, :scheduled, :executing, :retryable], period: :infinity]

  alias ReviewRelay.Workers.TenantJob

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"tenant_id" => tenant_id} = args}) do
    TenantJob.with_enabled_tenant(tenant_id, fn tenant ->
      clocks = TenantJob.clocks(args)
      TenantJob.step(tenant, "review poll", fn -> ReviewRelay.Reviews.Poller.poll_tenant(tenant.id) end)

      if clocks[:release_notes],
        do: TenantJob.step(tenant, "release notes", fn -> ReviewRelay.Reviews.Poller.sync_release_notes(tenant.id) end)

      if Map.get(args, "process", true),
        do: ReviewRelay.Workers.Processing.run(tenant, Map.delete(clocks, :release_notes))

      :ok
    end)
  end

  @doc "Enqueues a poll for a tenant right now (\"poll now\")."
  def enqueue_now(tenant_id), do: %{tenant_id: tenant_id, clocks: %{}} |> new() |> Oban.insert()
end
