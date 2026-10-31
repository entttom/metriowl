defmodule ReviewRelay.Workers.Scheduler do
  @moduledoc """
  Per-tenant scheduling, replacing the timers of `src/worker.ts`.

  * every 15 s: one `ReviewRelay.Workers.Delivery` job per enabled tenant (queue `delivery`, limit 4)
  * every 60 s: one `ReviewRelay.Workers.Processing` job per tenant (queue `processing`, limit 3); a store poll
    (`ReviewRelay.Workers.StorePoll`, queue `polling`) is enqueued instead when the runtime poll interval has elapsed,
    and the poll job runs the processing pass right after it — like the Node.js worker
  * every 10 s: Telegram pollers are reconciled with the enabled bots of all enabled tenants
  * tenants are re-read on every tick, so disabled tenants stop at once and new tenants start at the next tick

  Jobs are unique per tenant while queued or running, so a slow tenant never piles up work and cannot hold up the
  others beyond its own queue slot. Periodic steps inside a pass (style learning, advanced intelligence, hourly
  insights, collaboration notifications, restore check …) are driven by the `clocks` map computed here.
  REVIEWRELAY_TENANT_ID limits all work to one tenant (debugging). In demo mode (`ReviewRelay.DemoMode`) no store
  polls are enqueued and no Telegram pollers are started.
  """
  use GenServer
  require Logger

  @tick_ms 5_000
  @delivery_s 15
  @processing_s 60
  @telegram_s 10

  # Periodic steps inside the processing pass, in seconds (src/worker.ts and src/lib/extension-automation.ts).
  @clocks %{
    style_learning: 600,
    advanced: 600,
    hourly: 3600,
    collaboration: 300,
    restore_check: 3600,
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
    if Application.get_env(:reviewrelay, :scheduler_enabled, true) do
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
    run_tick(state, now)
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
      if now - state.telegram_at >= @telegram_s and ReviewRelay.DemoMode.outbound_allowed?() do
        safe(fn -> ReviewRelay.Telegram.Bots.reconcile(ids) end, "telegram reconcile")
        now
      else
        state.telegram_at
      end

    %{state | tenants: known, telegram_at: telegram_at}
  end

  defp new_runtime(_now) do
    # 0 = never run: the first tick of a tenant runs a poll, the processing pass with every clock due, and delivery.
    %{delivery_at: 0, processing_at: 0, poll_at: 0, clocks: Map.new(@clocks, fn {k, _} -> {k, 0} end)}
  end

  defp schedule_tenant(tenant_id, runtime, now) do
    runtime =
      if now - runtime.delivery_at >= @delivery_s do
        enqueue(ReviewRelay.Workers.Delivery, %{tenant_id: tenant_id})
        %{runtime | delivery_at: now}
      else
        runtime
      end

    if now - runtime.processing_at >= @processing_s do
      {due, clocks} = due_clocks(runtime.clocks, now)
      # Demo mode: no store polls (no outbound traffic); the processing pass still runs.
      poll_due =
        ReviewRelay.DemoMode.outbound_allowed?() and
          now - runtime.poll_at >= ReviewRelay.RuntimeConfig.poll_interval_seconds()

      if poll_due do
        enqueue(ReviewRelay.Workers.StorePoll, %{tenant_id: tenant_id, clocks: due})
        %{runtime | processing_at: now, poll_at: now, clocks: clocks}
      else
        enqueue(ReviewRelay.Workers.Processing, %{tenant_id: tenant_id, clocks: Map.delete(due, :release_notes)})
        %{runtime | processing_at: now, clocks: Map.put(clocks, :release_notes, runtime.clocks.release_notes)}
      end
    else
      runtime
    end
  end

  defp due_clocks(last, now) do
    Enum.reduce(@clocks, {%{}, last}, fn {name, interval}, {due, acc} ->
      if now - Map.get(acc, name, 0) >= interval,
        do: {Map.put(due, name, true), Map.put(acc, name, now)},
        else: {due, acc}
    end)
  end

  defp enqueue(worker, args) do
    args |> worker.new() |> Oban.insert()
  rescue
    error -> Logger.error("[scheduler] enqueue #{inspect(worker)} failed: #{Exception.message(error)}")
  end

  defp enabled_tenants do
    only = ReviewRelay.Env.app_env("TENANT_ID")
    ReviewRelay.Tenants.list(false) |> Enum.filter(&(is_nil(only) or &1.id == only))
  end

  defp safe(fun, label) do
    fun.()
  rescue
    error -> Logger.error("[scheduler] #{label} failed: #{Exception.message(error)}")
  end
end
