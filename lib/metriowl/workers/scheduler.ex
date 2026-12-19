defmodule MetriOwl.Workers.Scheduler do
  @moduledoc """
  Per-tenant scheduling, replacing the timers of `src/worker.ts`.

  * every 15 s: one `MetriOwl.Workers.Delivery` job per enabled tenant (queue `delivery`, limit 4)
  * every 60 s: one `MetriOwl.Workers.Processing` job per tenant (queue `processing`, limit 3); a store poll
    (`MetriOwl.Workers.StorePoll`, queue `polling`) is enqueued instead when the runtime poll interval has elapsed,
    and the poll job runs the processing pass right after it — like the Node.js worker
  * every 30 min: one `MetriOwl.Workers.SalesSync` job per tenant (queue `sales`, limit 2): Apple sales/analytics/finance
    import, insights, alerts and reports. The job itself decides what is due (Apple publishes daily reports once a day).
    Not enqueued in demo mode (no outbound traffic; demo sales data is seeded).
  * every hour: one `MetriOwl.Workers.ProductAnalyticsMaintenance` job per tenant (queue `maintenance`): product
    analytics aggregates, retention cohorts and deletion after the retention periods (no outbound traffic, so also in
    demo mode)
  * every minute: one `MetriOwl.Workers.SupportKnownIssues` job per tenant (queue `processing`): closing messages for
    conversations linked with a known issue that was fixed (local work only, so also in demo mode)
  * every hour: one `MetriOwl.Workers.SupportMaintenance` job per tenant (queue `maintenance`): support retention and
    orphaned attachment files (no outbound traffic, so also in demo mode)
  * every hour: one `MetriOwl.Workers.SupportGitHubSync` job per tenant (queue `polling`): GitHub issues of the
    support inbox, backfill and missed events (not in demo mode)
  * every 10 s: Telegram pollers are reconciled with the enabled bots of all enabled tenants
  * tenants are re-read on every tick, so disabled tenants stop at once and new tenants start at the next tick

  Jobs are unique per tenant while queued or running (store poll and processing share one lane, see
  `MetriOwl.Workers.TenantJob.lane_args/2`), so a slow tenant never piles up work, never runs two passes at once
  and cannot hold up the others beyond its own queue slot. Clocks only advance when a job was actually inserted. Periodic steps inside a pass (style learning, advanced intelligence, hourly
  insights, collaboration notifications, restore check …) are driven by the `clocks` map computed here.
  METRIOWL_TENANT_ID limits all work to one tenant (debugging). In demo mode (`MetriOwl.DemoMode`) no store
  polls are enqueued and no Telegram pollers are started.
  """
  use GenServer
  require Logger

  alias MetriOwl.Telegram.Bots

  @tick_ms 5_000
  @delivery_s 15
  @processing_s 60
  @telegram_s 10
  @sales_s 1800
  @product_analytics_s 3600
  @support_s 3600
  @support_issues_s 60
  @support_github_s 3600

  # Periodic steps inside the processing pass, in seconds (src/worker.ts and src/lib/extension-automation.ts).
  @clocks %{
    style_learning: 600,
    advanced: 600,
    hourly: 3600,
    collaboration: 300,
    restore_check: 3600,
    restore_test: 6 * 3600,
    abuse: 600,
    release_gates: 600,
    service_status: 600,
    telemetry: 900,
    issue_links: 900,
    external_backup: 3600,
    draft_explanations: 60,
    release_notes: 6 * 3600
  }

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Clock intervals in seconds (for documentation and tests)."
  def clock_intervals, do: @clocks

  @doc "Runs one scheduling tick synchronously (tests)."
  def tick(now \\ System.system_time(:second)), do: GenServer.call(__MODULE__, {:tick, now})

  @impl true
  def init(_opts) do
    if Application.get_env(:metriowl, :scheduler_enabled, true) do
      Process.send_after(self(), :tick, 1_000)
    end

    {:ok, %{tenants: %{}, telegram_at: 0}}
  end

  @impl true
  def handle_info(:tick, state) do
    state = safe_tick(state, System.system_time(:second))
    Process.send_after(self(), :tick, @tick_ms)
    {:noreply, state}
  end

  @impl true
  def handle_call({:tick, now}, _from, state), do: {:reply, :ok, safe_tick(state, now)}

  defp safe_tick(state, now) do
    if leader?() do
      run_tick(state, now)
    else
      # Several nodes: only Oban's leader schedules and runs the Telegram pollers (two long polls of one bot would
      # conflict at Telegram). Pollers left over from an earlier leadership are stopped.
      if Bots.running() != [],
        do: safe(&Bots.stop_all/0, "telegram stop (not leader)")

      %{state | tenants: %{}, telegram_at: 0}
    end
  rescue
    error ->
      Logger.error("[scheduler] tick failed: #{Exception.message(error)}")
      state
  end

  defp run_tick(state, now) do
    tenants = enabled_tenants()
    ids = Enum.map(tenants, & &1.id)

    known =
      state.tenants
      |> Map.take(ids)
      |> then(fn known -> Enum.reduce(ids, known, &Map.put_new(&2, &1, new_runtime(now))) end)

    known = Map.new(known, fn {id, runtime} -> {id, schedule_tenant(id, runtime, now)} end)

    telegram_at =
      if now - state.telegram_at >= @telegram_s and MetriOwl.DemoMode.outbound_allowed?() do
        safe(fn -> Bots.reconcile(ids) end, "telegram reconcile")
        now
      else
        state.telegram_at
      end

    %{state | tenants: known, telegram_at: telegram_at}
  end

  defp new_runtime(_now) do
    # 0 = never run: the first tick of a tenant runs a poll, the processing pass with every clock due, and delivery.
    %{
      delivery_at: 0,
      processing_at: 0,
      poll_at: 0,
      sales_at: 0,
      product_analytics_at: 0,
      clocks: Map.new(@clocks, fn {k, _} -> {k, 0} end)
    }
  end

  # Clocks, `poll_at` and the pass times only advance when the job was really inserted: a job dropped as a duplicate
  # (the tenant's pass is still queued or running) or a failed insert leaves everything due for the next tick, so no
  # due step is skipped for a whole interval (TS: the timestamps advance inside the pass that actually runs).
  defp schedule_tenant(tenant_id, runtime, now) do
    runtime =
      if now - runtime.delivery_at >= @delivery_s and
           enqueue(MetriOwl.Workers.Delivery.new(%{tenant_id: tenant_id})),
         do: %{runtime | delivery_at: now},
         else: runtime

    runtime = schedule_sales(tenant_id, runtime, now)
    runtime = schedule_product_analytics(tenant_id, runtime, now)
    runtime = schedule_support(tenant_id, runtime, now)
    runtime = schedule_support_issues(tenant_id, runtime, now)
    runtime = schedule_support_github(tenant_id, runtime, now)

    if now - runtime.processing_at >= @processing_s do
      {due, clocks} = due_clocks(runtime.clocks, now)
      # Demo mode: no store polls (no outbound traffic); the processing pass still runs.
      poll_due =
        MetriOwl.DemoMode.outbound_allowed?() and
          now - runtime.poll_at >= MetriOwl.RuntimeConfig.poll_interval_seconds()

      cond do
        not poll_due ->
          if enqueue(MetriOwl.Workers.Processing.job(tenant_id, Map.delete(due, :release_notes))),
            do: %{runtime | processing_at: now, clocks: Map.put(clocks, :release_notes, runtime.clocks.release_notes)},
            else: runtime

        enqueue(MetriOwl.Workers.StorePoll.job(tenant_id, due)) ->
          %{runtime | processing_at: now, poll_at: now, clocks: clocks}

        true ->
          runtime
      end
    else
      runtime
    end
  end

  # Sales analytics import (queue `sales`). Like the other clocks it only advances when the job was really inserted.
  defp schedule_sales(tenant_id, runtime, now) do
    if now - runtime.sales_at >= @sales_s and MetriOwl.DemoMode.outbound_allowed?() and
         enqueue(MetriOwl.Workers.SalesSync.new(%{tenant_id: tenant_id})),
       do: %{runtime | sales_at: now},
       else: runtime
  end

  # Product analytics maintenance (queue `maintenance`); local work only, so it also runs in demo mode.
  defp schedule_product_analytics(tenant_id, runtime, now) do
    if now - Map.get(runtime, :product_analytics_at, 0) >= @product_analytics_s and
         enqueue(MetriOwl.Workers.ProductAnalyticsMaintenance.new(%{tenant_id: tenant_id})),
       do: Map.put(runtime, :product_analytics_at, now),
       else: runtime
  end

  # Support retention and orphaned attachment files (queue `maintenance`); local work only, so it also runs in demo mode.
  defp schedule_support(tenant_id, runtime, now) do
    if now - Map.get(runtime, :support_at, 0) >= @support_s and
         enqueue(MetriOwl.Workers.SupportMaintenance.new(%{tenant_id: tenant_id})),
       do: Map.put(runtime, :support_at, now),
       else: runtime
  end

  # Closing messages of fixed known issues (queue `processing`); local work only, so it also runs in demo mode.
  defp schedule_support_issues(tenant_id, runtime, now) do
    if now - Map.get(runtime, :support_issues_at, 0) >= @support_issues_s and
         enqueue(MetriOwl.Workers.SupportKnownIssues.new(%{tenant_id: tenant_id})),
       do: Map.put(runtime, :support_issues_at, now),
       else: runtime
  end

  # Abgleich of GitHub issues in the support inbox (queue `polling`, change add-github-issues-inbox); outbound, so not
  # in demo mode. Webhooks deliver at once; this catches up on missed events and runs the backfill.
  defp schedule_support_github(tenant_id, runtime, now) do
    if now - Map.get(runtime, :support_github_at, 0) >= @support_github_s and MetriOwl.DemoMode.outbound_allowed?() and
         enqueue(MetriOwl.Workers.SupportGitHubSync.new(%{tenant_id: tenant_id})),
       do: Map.put(runtime, :support_github_at, now),
       else: runtime
  end

  defp due_clocks(last, now) do
    Enum.reduce(@clocks, {%{}, last}, fn {name, interval}, {due, acc} ->
      if now - Map.get(acc, name, 0) >= interval,
        do: {Map.put(due, name, true), Map.put(acc, name, now)},
        else: {due, acc}
    end)
  end

  # true when a new job was inserted; false for a unique conflict or a failed insert.
  defp enqueue(changeset) do
    case Oban.insert(changeset) do
      {:ok, %Oban.Job{conflict?: false}} ->
        true

      {:ok, %Oban.Job{conflict?: true}} ->
        false

      {:error, reason} ->
        Logger.error("[scheduler] enqueue #{changeset.changes[:worker]} failed: #{inspect(reason)}")
        false
    end
  rescue
    error ->
      Logger.error("[scheduler] enqueue #{changeset.changes[:worker]} failed: #{Exception.message(error)}")
      false
  end

  # Oban's peer election (Postgres) picks one leader per cluster; a single node is always the leader. In Oban's
  # testing modes there is no election, so the scheduler acts as leader.
  defp leader? do
    case Oban.config(Oban) do
      %{testing: testing} when testing in [:manual, :inline] -> true
      _ -> Oban.Peer.leader?(Oban)
    end
  rescue
    _ -> false
  end

  defp enabled_tenants do
    only = MetriOwl.Env.app_env("TENANT_ID")
    MetriOwl.Tenants.list(false) |> Enum.filter(&(is_nil(only) or &1.id == only))
  end

  defp safe(fun, label) do
    fun.()
  rescue
    error -> Logger.error("[scheduler] #{label} failed: #{Exception.message(error)}")
  end
end
