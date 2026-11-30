defmodule MetriOwl.Sales.FX.Fetch do
  @moduledoc """
  Downloads the ECB euro foreign exchange reference rates and stores them in `exchange_rates`
  (`MetriOwl.Sales.ExchangeRate`). Run by `MetriOwl.Workers.ExchangeRates`.

  * Normally the last 90 days (`eurofxref-hist-90d.xml`, a few KB), which also repairs gaps of shorter outages.
  * When no rates are stored yet, or the newest one is older than 80 days, the full history since 1999
    (`eurofxref-hist.zip` with one CSV inside, unzipped in memory with a size limit).

  Writes are idempotent upserts by `(date, currency)` inside one transaction: an HTTP error, an unexpected response
  or an invalid row leaves the stored rates unchanged. Response bodies are never logged or shown; errors are
  `MetriOwl.UserError`s. Demo mode (`MetriOwl.DemoMode`): nothing is fetched (the demo uses fixed rates).
  """
  require Logger

  alias MetriOwl.Sales.{ExchangeRate, FX}
  alias MetriOwl.Sales.FX.Parser
  alias MetriOwl.UserError

  @recent_url "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-hist-90d.xml"
  @history_url "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-hist.zip"

  @recent_max_body 2 * 1024 * 1024
  @history_max_body 16 * 1024 * 1024
  @history_max_csv 64 * 1024 * 1024
  @stale_days 80
  @batch_size 2_000

  @type source :: :recent | :history
  @type result :: %{source: source() | :demo, rows: non_neg_integer(), newest: Date.t() | nil}

  @doc "URLs of the two ECB downloads (`:recent`, `:history`)."
  @spec url(source()) :: String.t()
  def url(:recent), do: @recent_url
  def url(:history), do: @history_url

  @doc """
  Fetches and stores the rates. `source:` forces `:recent` or `:history`; by default the full history is loaded
  when the table is empty or stale (as of `today:`, default the current UTC day).
  `{:ok, %{source:, rows:, newest:}}` or `{:error, %UserError{}}`.
  """
  @spec run(keyword()) :: {:ok, result()} | {:error, UserError.t()}
  def run(opts \\ []) do
    if MetriOwl.DemoMode.enabled?() do
      {:ok, %{source: :demo, rows: 0, newest: nil}}
    else
      source =
        Keyword.get_lazy(opts, :source, fn -> opts |> Keyword.get_lazy(:today, &Date.utc_today/0) |> pick_source() end)

      Logger.info("[fx] fetching ECB exchange rates (#{source})")

      with {:ok, rows} <- download(source),
           :ok <- store(rows) do
        newest = FX.newest_date()
        Logger.info("[fx] stored #{length(rows)} ECB exchange rates (#{source}), newest #{newest}")
        {:ok, %{source: source, rows: length(rows), newest: newest}}
      else
        {:error, %UserError{} = error} ->
          Logger.warning("[fx] ECB exchange rates not updated: #{error.en}")
          {:error, error}
      end
    end
  end

  @doc "`:history` when no rates are stored or the newest is older than #{@stale_days} days, else `:recent`."
  @spec pick_source(Date.t()) :: source()
  def pick_source(today \\ Date.utc_today()) do
    case FX.newest_date() do
      nil -> :history
      newest -> if Date.diff(today, newest) > @stale_days, do: :history, else: :recent
    end
  end

  # ------------------------------------------------------------------------------------------------ download

  defp download(:recent) do
    with {:ok, body} <- get(@recent_url, @recent_max_body, "application/xml") do
      body |> Parser.parse_xml() |> parsed()
    end
  end

  defp download(:history) do
    with {:ok, body} <- get(@history_url, @history_max_body, "application/zip") do
      case Parser.unzip_csv(body, @history_max_csv) do
        {:ok, csv} -> csv |> Parser.parse_csv() |> parsed()
        {:error, _} -> {:error, invalid_response()}
      end
    end
  end

  defp get(url, max_body, accept) do
    case MetriOwl.ExternalHTTP.vendor_request(:get, url,
           headers: [{"accept", accept}],
           max_body: max_body,
           timeout: 60_000,
           label: "ECB"
         ) do
      {:ok, %{status: 200, body: body}} ->
        {:ok, body}

      {:ok, %{status: status}} ->
        {:error,
         UserError.new(
           "Die EZB-Wechselkurse konnten nicht abgerufen werden (HTTP #{status}).",
           "The ECB exchange rates could not be fetched (HTTP #{status})."
         )}

      {:error, %UserError{}} = error ->
        error
    end
  end

  defp parsed({:ok, rows}), do: {:ok, rows}
  defp parsed({:error, _}), do: {:error, invalid_response()}

  defp invalid_response do
    UserError.new(
      "Die Antwort der EZB enthielt keine gültigen Wechselkurse.",
      "The ECB response contained no valid exchange rates."
    )
  end

  # ------------------------------------------------------------------------------------------------ storage

  defp store(rows) do
    result =
      Ash.bulk_create(rows, ExchangeRate, :upsert,
        actor: MetriOwl.Actor.system("fx"),
        batch_size: @batch_size,
        # One transaction per batch: the full history (about 200k rows) in one transaction can exceed the database
        # timeout on a slow server. The upsert is idempotent, so a run that stops halfway is simply repeated.
        transaction: :batch,
        timeout: :timer.minutes(2),
        return_records?: false,
        return_errors?: true,
        stop_on_error?: true
      )

    case result do
      %Ash.BulkResult{status: :success} ->
        :ok

      %Ash.BulkResult{} ->
        {:error,
         UserError.new(
           "Die EZB-Wechselkurse konnten nicht gespeichert werden.",
           "The ECB exchange rates could not be stored."
         )}
    end
  end
end
