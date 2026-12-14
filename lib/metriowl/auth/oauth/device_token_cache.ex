defmodule MetriOwl.Auth.OAuth.DeviceTokenCache do
  @moduledoc """
  In-memory memo of the device behind an access token of a MetriOwl app (token hash → device id), so the per-device
  rate limit (`MetriOwl.Auth.OAuth.device_id_for_token/1`) does not cost a database query on every request.

  Only tokens that exist are remembered, for ten minutes. A token never changes its device, and an entry decides
  nothing but the counter a request counts against: whether the token is still valid is checked by
  `MetriOwl.Auth.OAuth.verify_device_token/2` on every call. The table holds hashes, never tokens. It is owned by
  this process, started under the application supervisor (`MetriOwl.Application`); without it nothing is remembered.
  """
  use GenServer

  @table :metriowl_device_token_cache
  @ttl_ms 600_000
  @sweep_ms 60_000

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    :ets.new(@table, [:named_table, :public, :set, read_concurrency: true, write_concurrency: true])
    Process.send_after(self(), :sweep, @sweep_ms)
    {:ok, nil}
  end

  @doc "The remembered device id of a token hash, or nil."
  @spec get(String.t()) :: String.t() | nil
  def get(hash) when is_binary(hash) do
    with true <- table?(),
         [{_, device_id, expires_ms}] <- :ets.lookup(@table, hash),
         true <- expires_ms > now() do
      device_id
    else
      _ -> nil
    end
  end

  @doc "Remembers the device id of a token hash; returns the device id."
  @spec put(String.t(), String.t()) :: String.t()
  def put(hash, device_id) when is_binary(hash) and is_binary(device_id) do
    if table?(), do: :ets.insert(@table, {hash, device_id, now() + @ttl_ms})
    device_id
  end

  @impl true
  def handle_info(:sweep, state) do
    :ets.select_delete(@table, [{{:_, :_, :"$1"}, [{:<, :"$1", now()}], [true]}])
    Process.send_after(self(), :sweep, @sweep_ms)
    {:noreply, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp table?, do: :ets.whereis(@table) != :undefined
  defp now, do: System.monotonic_time(:millisecond)
end
