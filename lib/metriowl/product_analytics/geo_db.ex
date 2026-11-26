defmodule MetriOwl.ProductAnalytics.GeoDB do
  @moduledoc """
  Keeps the local GeoIP database of this node up to date (one process per node, started by the application unless
  `METRIOWL_GEOIP=off`, in demo mode or in tests).

  * Source: DB-IP Lite (`https://download.db-ip.com/free/dbip-<country|city>-lite-<YYYY-MM>.mmdb.gz`, CC BY 4.0,
    no account), the edition chosen by `METRIOWL_GEOIP` (`country` by default, about 8–10 MB in memory; `city` adds
    regions, about 120–130 MB).
  * Stored under `<METRIOWL_DATA_DIR>/geoip/`, downloaded when missing or older than 35 days (DB-IP publishes
    monthly; the current month's file may not exist yet in its first days, then the previous month is used), checked
    once a day. Downloads go through `MetriOwl.ExternalHTTP.vendor_request/3` (fixed vendor host).
  * Loaded into memory with Geolix (`MetriOwl.ProductAnalytics.Geo.database/0`). A failed download keeps the
    previous file; without any file lookups return nothing.
  """
  use GenServer

  require Logger

  alias MetriOwl.ProductAnalytics.Geo

  @check_ms :timer.hours(24)
  @retry_ms :timer.hours(1)
  @max_age_days 35
  @host "https://download.db-ip.com/free/"

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Child spec for the application supervisor, or nil when GeoIP is off for this server."
  def child_spec_if_enabled do
    if Geo.mode() != :off and not MetriOwl.DemoMode.enabled?() and
         Application.get_env(:metriowl, :geoip_autostart, true),
       do: __MODULE__
  end

  @impl true
  def init(_opts) do
    # Let the application finish booting before the first (possibly large) download.
    Process.send_after(self(), :check, :timer.seconds(20))
    {:ok, %{loaded_mtime: nil}}
  end

  @impl true
  def handle_info(:check, state) do
    state =
      try do
        refresh(state)
      rescue
        error ->
          Logger.warning("[geoip] update failed: #{error |> Exception.message() |> String.slice(0, 200)}")
          state
      end

    # Without a loaded database the next attempt comes after an hour, otherwise after a day.
    Process.send_after(self(), :check, if(state.loaded_mtime, do: @check_ms, else: @retry_ms))
    {:noreply, state}
  end

  defp refresh(state) do
    mode = Geo.mode()
    path = path(mode)

    if stale?(path) do
      case download(mode, Date.utc_today(), path <> ".tmp") do
        :ok -> install(path)
        {:error, reason} -> Logger.warning("[geoip] download failed: #{reason}")
      end
    end

    load(path, state)
  end

  @doc "Path of the database file of a mode."
  def path(mode), do: Path.join([MetriOwl.Env.data_dir(), "geoip", "dbip-#{mode}-lite.mmdb"])

  defp stale?(path) do
    case File.stat(path, time: :posix) do
      {:ok, %{mtime: mtime}} -> System.os_time(:second) - mtime > @max_age_days * 86_400
      _ -> true
    end
  end

  @doc false
  def download(mode, today, target) do
    previous = today |> Date.beginning_of_month() |> Date.add(-1)

    Enum.reduce_while([today, previous], {:error, "no file"}, fn day, _acc ->
      month = day |> Date.to_iso8601() |> String.slice(0, 7)
      url = "#{@host}dbip-#{mode}-lite-#{month}.mmdb.gz"

      case MetriOwl.ExternalHTTP.vendor_request(:get, url,
             max_body: 200 * 1024 * 1024,
             timeout: 120_000,
             label: "DB-IP"
           ) do
        {:ok, %{status: 200, body: body}} when is_binary(body) ->
          case gunzip_to(body, target) do
            :ok -> {:halt, :ok}
            :error -> {:cont, {:error, "invalid archive"}}
          end

        {:ok, %{status: status}} ->
          {:cont, {:error, "HTTP #{status}"}}

        {:error, error} ->
          {:cont, {:error, Map.get(error, :en, "request failed")}}
      end
    end)
  end

  # Inflates in chunks straight into the file (the unpacked city database is ~130 MB; it is never held as one binary
  # next to the download). An MMDB file contains its metadata marker near the end.
  defp gunzip_to(body, target) do
    :ok = :filelib.ensure_dir(target)
    z = :zlib.open()

    try do
      :ok = :zlib.inflateInit(z, 31)
      {:ok, file} = :file.open(target, [:write, :raw, :binary])

      try do
        inflate(z, file, :zlib.safeInflate(z, body))
      after
        :file.close(file)
      end

      if mmdb?(target), do: :ok, else: :error
    rescue
      _ -> :error
    after
      :zlib.close(z)
    end
  end

  defp inflate(z, file, {:continue, chunk}) do
    :ok = :file.write(file, chunk)
    inflate(z, file, :zlib.safeInflate(z, []))
  end

  defp inflate(_z, file, {:finished, chunk}), do: :file.write(file, chunk)

  defp mmdb?(path) do
    {:ok, %{size: size}} = File.stat(path)
    {:ok, file} = :file.open(path, [:read, :raw, :binary])

    try do
      tail = min(size, 200_000)

      case :file.pread(file, size - tail, tail) do
        {:ok, data} -> :binary.match(data, "\xAB\xCD\xEFMaxMind.com") != :nomatch
        _ -> false
      end
    after
      :file.close(file)
    end
  end

  # The path is the fixed file name below METRIOWL_DATA_DIR (no input); replaced atomically.
  defp install(path) do
    :ok = :file.rename(path <> ".tmp", path)
    {:ok, %{size: size}} = File.stat(path)
    Logger.info("[geoip] database updated (#{div(size, 1024 * 1024)} MB)")
  end

  defp load(path, state) do
    case File.stat(path, time: :posix) do
      {:ok, %{mtime: mtime}} when mtime != state.loaded_mtime ->
        :ok =
          Geolix.load_database(%{
            id: Geo.database(),
            adapter: Geolix.Adapter.MMDB2,
            source: path,
            result_as: :raw
          })

        %{state | loaded_mtime: mtime}

      _ ->
        state
    end
  end
end
