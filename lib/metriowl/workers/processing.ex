defmodule MetriOwl.Workers.Processing do
  @moduledoc """
  Processing pass of one tenant (every 60 s and right after each store poll), in the order of `src/worker.ts`:
  AI (enrichment, classification, backtranslation, draft explanations, style learning), product intelligence
  (triage, incidents, feature requests, GitHub syncs, follow-ups, severity SLA, abuse, external feedback polls),
  trend alerts, cleanup of old read reports and of ended device sessions, settings automation (support tickets, issue links, release gates, service status, external backup,
  restore check), advanced/predictive intelligence and collaboration notifications.

  Shares the uniqueness lane of `MetriOwl.Workers.StorePoll` (unique on `[:tenant_id, :lane]` across both
  workers): one processing pass per tenant at a time, like `processingRunning` in `src/worker.ts`.
  """
  use Oban.Worker,
    queue: :processing,
    max_attempts: 1,
    unique: [
      fields: [:args],
      keys: [:tenant_id, :lane],
      states: [:available, :scheduled, :executing, :retryable],
      period: :infinity
    ]

  alias MetriOwl.Notifications.Delivery
  alias MetriOwl.Workers.TenantJob

  @doc "Job changeset for a processing pass with the due `clocks` (in the shared processing lane)."
  def job(tenant_id, clocks \\ %{}), do: new(TenantJob.lane_args(tenant_id, clocks))

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"tenant_id" => tenant_id} = args}) do
    TenantJob.with_enabled_tenant(tenant_id, fn tenant ->
      run(tenant, TenantJob.clocks(args))
      :ok
    end)
  end

  @doc "Runs the processing pass (also used by the store poll job and the demo seed)."
  def run(tenant, clocks) do
    id = tenant.id
    # Order of `processTenantWork` (src/worker.ts): AI enrichment/classification, intelligence detection, trend
    # alerts, …, advanced intelligence → severity SLA, scheduled insights → competitor/feedback polls, collaboration.
    TenantJob.step(tenant, "ai processing", fn -> MetriOwl.AI.Processing.run_tenant(id, clocks) end)
    TenantJob.step(tenant, "intelligence processing", fn -> MetriOwl.Intelligence.Processing.run_base(id) end)
    TenantJob.step(tenant, "trend alerts", fn -> Delivery.run_trend_alerts(id) end)
    TenantJob.step(tenant, "notification cleanup", fn -> Delivery.prune(id) end)
    # Ended device sessions of the MetriOwl apps (revoked, or unused past 90 days) with device and push target.
    TenantJob.step(tenant, "device session cleanup", fn -> MetriOwl.Auth.OAuth.Devices.purge_expired(id) end)

    TenantJob.step(tenant, "settings automation", fn ->
      MetriOwl.Settings.Processing.run_tenant(id, Map.put(clocks, :scheduler, true))
    end)

    if clocks[:telemetry],
      do: TenantJob.step(tenant, "telemetry sync", fn -> MetriOwl.Public.Handoffs.sync_telemetry(id) end)

    TenantJob.step(tenant, "insights processing", fn -> MetriOwl.Insights.Processing.run_tenant(id, clocks) end)

    TenantJob.step(tenant, "intelligence periodic steps", fn ->
      MetriOwl.Intelligence.Processing.run_periodic(id, clocks)
    end)

    if clocks[:collaboration],
      do:
        TenantJob.step(tenant, "collaboration notifications", fn ->
          Delivery.run_collaboration(id)
        end)

    :ok
  end
end
