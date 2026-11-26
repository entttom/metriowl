defmodule ReviewRelay.Workers.ExchangeRates do
  @moduledoc """
  Server-wide job (queue `maintenance`, not per tenant): refreshes the ECB euro reference rates with
  `ReviewRelay.Sales.FX.Fetch.run/1`.

  Scheduled every 6 hours by the Oban cron entry in `config/config.exs` (the ECB publishes once per working day at
  about 16:00 CET, so a few runs a day pick up each publication soon and retry outages). Oban's cron plugin runs
  on the leader node only; the job is unique while queued or running, so manual and cron runs never overlap.
  An HTTP or parse error fails the attempt (max. 3), the stored rates stay unchanged. In demo mode
  (`ReviewRelay.DemoMode`) the job does nothing.
  """
  use Oban.Worker,
    queue: :maintenance,
    max_attempts: 3,
    unique: [period: :infinity, states: [:available, :scheduled, :executing, :retryable]]

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    if ReviewRelay.DemoMode.enabled?() do
      :ok
    else
      case ReviewRelay.Sales.FX.Fetch.run() do
        {:ok, _result} -> :ok
        {:error, error} -> {:error, error.en}
      end
    end
  end
end
