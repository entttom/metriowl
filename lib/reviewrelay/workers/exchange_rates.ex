defmodule ReviewRelay.Workers.ExchangeRates do
  @moduledoc """
  Server-wide job (queue `maintenance`, not per tenant): refreshes the ECB euro reference rates with
  `ReviewRelay.Sales.FX.Fetch.run/1`.

  Scheduled every 6 hours by the Oban cron entry in `config/config.exs` (the ECB publishes once per working day at
  about 16:00 CET, so a few runs a day pick up each publication soon and retry outages). Oban's cron plugin runs
  on the leader node only; the job is unique while queued or running, so manual and cron runs never overlap.
  An HTTP or parse error fails the attempt (max. 3), the stored rates stay unchanged. In demo mode
  (`ReviewRelay.DemoMode`) the job does nothing.

  `ensure_fresh/1` runs once after every start (a deploy): when no rate is stored yet or the newest one is older
  than `@stale_days` days, it enqueues the job right away instead of waiting for the next cron slot.
  """
  require Logger

  use Oban.Worker,
    queue: :maintenance,
    max_attempts: 3,
    unique: [period: :infinity, states: [:available, :scheduled, :executing, :retryable]]

  @stale_days 3

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    if ReviewRelay.DemoMode.enabled?() do
      :ok
    else
      try do
        case ReviewRelay.Sales.FX.Fetch.run() do
          {:ok, _result} -> :ok
          {:error, error} -> {:error, error.en}
        end
      rescue
        # Oban records a crash without logging it; the log line makes a failed fetch visible in the server logs.
        error ->
          Logger.warning("[fx] exchange rate fetch crashed: #{error |> Exception.message() |> String.slice(0, 300)}")
          reraise error, __STACKTRACE__
      end
    end
  end

  @doc """
  Enqueues a fetch when the stored rates are missing or older than #{@stale_days} days (`:ok` otherwise, also in demo
  mode). `:today` (option) for tests. Never raises: a failing check only logs, the cron entry fetches later anyway.
  """
  @spec ensure_fresh(keyword()) :: :enqueued | :fresh | :skipped
  def ensure_fresh(opts \\ []) do
    today = Keyword.get_lazy(opts, :today, &Date.utc_today/0)

    cond do
      ReviewRelay.DemoMode.enabled?() ->
        :skipped

      stale?(ReviewRelay.Sales.FX.newest_date(), today) ->
        {:ok, _job} = Oban.insert(new(%{}))
        Logger.info("[fx] exchange rates missing or stale, fetch enqueued")
        :enqueued

      true ->
        :fresh
    end
  rescue
    error ->
      Logger.warning(
        "[fx] could not check the exchange rates at start: #{Exception.message(error) |> String.slice(0, 200)}"
      )

      :skipped
  end

  defp stale?(nil, _today), do: true
  defp stale?(%Date{} = newest, today), do: Date.diff(today, newest) > @stale_days
end
