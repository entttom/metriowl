defmodule ReviewRelay.Workers.DemoSandboxes do
  @moduledoc """
  Demo mode only (`ReviewRelay.DemoMode`): keeps the per-visitor sandboxes in shape (`ReviewRelay.DemoMode.Sandbox`).

    * deletes sandboxes past their lifetime or idle too long (`Sandbox.expire_due/0`),
    * refills the pool of ready sandboxes (`Sandbox.refill/0`),
    * deletes statistic events older than 90 days (`ReviewRelay.DemoMode.Stats.prune/0`).

  Runs every minute through the Oban cron entry of `config/runtime.exs`, once on start
  (`ReviewRelay.DemoMode.Bootstrap`) and after every claim. Unique, so claims in a burst enqueue one job.
  """
  use Oban.Worker,
    queue: :maintenance,
    max_attempts: 1,
    unique: [period: 60, states: [:available, :scheduled, :executing]]

  require Logger

  alias ReviewRelay.DemoMode.{Sandbox, Stats}

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    if ReviewRelay.DemoMode.enabled?() do
      expired = Sandbox.expire_due()
      created = Sandbox.refill()
      Stats.prune()

      if expired + created > 0,
        do: Logger.info("[demo] sandboxes: #{expired} expired, #{created} seeded into the pool")

      :ok
    else
      {:cancel, :demo_mode_disabled}
    end
  end
end
