defmodule ReviewRelay.Telegram.Bots do
  @moduledoc """
  Telegram bot pollers (owner: Notifications; `ensureTelegramLoops` of src/worker.ts).

  `reconcile/1` is called every 10–30 s by the scheduler with the ids of the enabled tenants. It starts one
  `ReviewRelay.Telegram.Poller` per enabled bot that has none and stops pollers of tenants that are no longer in the
  list and of bots that were disabled or deleted. Pollers also stop on their own when they notice that.
  """

  require Ash.Query
  require Logger
  alias ReviewRelay.Notifications.{Data, TelegramBot}
  alias ReviewRelay.Telegram.Poller

  @doc "Starts/stops one poller per enabled bot of the given enabled tenants (called every 10–30 s by the scheduler)."
  def reconcile(tenant_ids), do: reconcile(tenant_ids, [])

  @doc "Like `reconcile/1`; `poller_opts` are passed to newly started pollers (tests use short timeouts)."
  def reconcile(tenant_ids, poller_opts) do
    discovered = tenant_ids |> List.wrap() |> Enum.map(&{&1, enabled_bot_keys(&1)})
    # A transient error while reading a tenant's bots keeps its running pollers (TS ensureTelegramLoops only starts
    # loops; a failed discovery must not stop the ones that already run).
    failed = for {tenant_id, :error} <- discovered, into: MapSet.new(), do: tenant_id
    wanted = for {_tenant_id, {:ok, keys}} <- discovered, key <- keys, into: MapSet.new(), do: key

    running = running()

    for {tenant_id, bot_id, pid} <- running,
        not MapSet.member?(failed, tenant_id),
        not MapSet.member?(wanted, {tenant_id, bot_id}) do
      _ = DynamicSupervisor.terminate_child(ReviewRelay.Telegram.BotSupervisor, pid)
    end

    running_keys = MapSet.new(running, fn {tenant_id, bot_id, _pid} -> {tenant_id, bot_id} end)

    for {tenant_id, bot_id} <- wanted, not MapSet.member?(running_keys, {tenant_id, bot_id}) do
      case DynamicSupervisor.start_child(ReviewRelay.Telegram.BotSupervisor, {Poller, {tenant_id, bot_id, poller_opts}}) do
        {:ok, _pid} ->
          :ok

        {:error, {:already_started, _pid}} ->
          :ok

        {:error, reason} ->
          Logger.error("[worker:#{tenant_id}] Telegram loop #{bot_id} failed to start: #{inspect(reason)}")
      end
    end

    :ok
  end

  defp enabled_bot_keys(tenant_id) do
    {:ok,
     TelegramBot
     |> Ash.Query.filter(enabled == true)
     |> Ash.Query.select([:id])
     |> Ash.read!(Data.opts(tenant_id))
     |> Enum.map(&{tenant_id, &1.id})}
  rescue
    error ->
      Logger.error("[worker:#{tenant_id}] Telegram loop discovery failed: #{Exception.message(error)}")
      :error
  end

  @doc "Running pollers as `{tenant_id, bot_id, pid}`."
  def running do
    Registry.select(ReviewRelay.Registry, [
      {{{:telegram_poller, :"$1", :"$2"}, :"$3", :_}, [], [{{:"$1", :"$2", :"$3"}}]}
    ])
  end

  @doc "Stops every poller (tests, shutdown)."
  def stop_all do
    for {_tenant_id, _bot_id, pid} <- running(),
        do: DynamicSupervisor.terminate_child(ReviewRelay.Telegram.BotSupervisor, pid)

    :ok
  end
end
