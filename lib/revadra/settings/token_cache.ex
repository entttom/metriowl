defmodule Revadra.Settings.TokenCache do
  @moduledoc """
  In-memory cache of GitHub installation tokens (`tenant:repo` → token), valid until 60 s before expiry and only
  for the configuration version it was issued for. The ETS table is owned by a small long-lived process that is
  started on first use (no supervision tree change needed; see "Wünsche an das Fundament").
  """

  @table :revadra_github_token_cache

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

  defp ensure_table do
    if :ets.whereis(@table) == :undefined do
      parent = self()

      spawn(fn ->
        try do
          :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
          send(parent, {__MODULE__, :ready})
          Process.sleep(:infinity)
        rescue
          ArgumentError -> send(parent, {__MODULE__, :ready})
        end
      end)

      receive do
        {__MODULE__, :ready} -> :ok
      after
        1_000 -> :ok
      end
    end

    :ok
  end
end
