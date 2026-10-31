defmodule ReviewRelay.Settings.TokenCache do
  @moduledoc """
  In-memory cache of GitHub installation tokens (`tenant:repo` → token), valid until 60 s before expiry and only
  for the configuration version it was issued for. The ETS table is owned by this process, started under the
  application supervisor (`ReviewRelay.Application`).
  """
  use GenServer

  @table :reviewrelay_github_token_cache

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
    {:ok, nil}
  end

  def get(tenant_id, repo, version) do
    ensure_table()
    now = System.system_time(:millisecond)

    case :ets.lookup(@table, {tenant_id, repo}) do
      [{_, token, ^version, expires_ms}] when expires_ms > now + 60_000 -> {:ok, token}
      _ -> :miss
    end
  end

  def put(tenant_id, repo, version, token, expires_ms) do
    ensure_table()
    :ets.insert(@table, {{tenant_id, repo}, token, version, expires_ms})
    :ok
  end

  def clear(tenant_id) do
    ensure_table()
    :ets.match_delete(@table, {{tenant_id, :_}, :_, :_, :_})
    :ok
  end

  # The table exists while the application runs; outside of it (scripts without the app) it is created lazily.
  defp ensure_table do
    if :ets.whereis(@table) == :undefined, do: GenServer.start(__MODULE__, nil, name: __MODULE__)
    :ok
  end
end
