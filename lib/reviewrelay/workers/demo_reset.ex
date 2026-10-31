defmodule ReviewRelay.Workers.DemoReset do
  @moduledoc """
  Demo mode only (`ReviewRelay.DemoMode`): re-creates the demo workspace with `ReviewRelay.DemoSeed.run(force: true)`.

  * Nightly at 03:30 UTC through the Oban cron entry that `config/runtime.exs` adds when `REVIEWRELAY_DEMO_MODE=1`.
  * Once on start with `%{"if_missing" => true}` (`ReviewRelay.DemoMode.Bootstrap`): seeds only when the demo tenant
    does not exist yet.

  Outside demo mode the job does nothing, so a stray job can never wipe a real installation's demo tenant.
  """
  use Oban.Worker,
    queue: :maintenance,
    max_attempts: 2,
    unique: [period: 300, states: [:available, :scheduled, :executing, :retryable]]

  require Logger

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    cond do
      not ReviewRelay.DemoMode.enabled?() ->
        {:cancel, :demo_mode_disabled}

      args["if_missing"] == true and ReviewRelay.DemoSeed.exists?() ->
        :ok

      true ->
        result = ReviewRelay.DemoSeed.run(force: true)
        Logger.info("[demo] demo workspace reset: #{result.apps} apps, #{result.reviews} reviews")
        :ok
    end
  end
end
