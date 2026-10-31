defmodule ReviewRelay.KeyLock do
  @moduledoc """
  Serializes work per key across all nodes with Postgres transaction-scoped advisory locks
  (replaces `src/lib/async-lock.ts`). Keys are taken in sorted order to avoid deadlocks.
  """

  @doc "Runs `fun` inside a transaction holding the advisory locks for all `keys`."
  def with_locks(keys, fun) when is_list(keys) and is_function(fun, 0) do
    ReviewRelay.Repo.transaction(fn ->
      keys
      |> Enum.map(&lock_id/1)
      |> Enum.uniq()
      |> Enum.sort()
      |> Enum.each(&ReviewRelay.Repo.query!("SELECT pg_advisory_xact_lock($1)", [&1]))

      fun.()
    end)
    |> case do
      {:ok, result} -> result
      {:error, reason} -> {:error, reason}
    end
  end

  def with_lock(key, fun), do: with_locks([key], fun)

  defp lock_id(key) do
    <<id::signed-integer-size(64), _::binary>> = :crypto.hash(:sha256, "reviewrelay-lock:" <> to_string(key))
    id
  end
end
