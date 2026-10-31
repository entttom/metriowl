defmodule ReviewRelay.Auth.LoginThrottle do
  @moduledoc """
  Persistent per-account sign-in throttle (`src/lib/login-throttle.ts`, table `login_throttles`).

  Key: `sha256_hex("reviewrelay-login:<scope>:<lowercased account>")`. 10 failures within 15 minutes block the account
  for 15 minutes; a success clears the row; rows untouched for 24 hours are pruned. Scopes in use:
  `tenant-directory` + email (password login), `tenant:<tenant id>` + user id (2FA, passkeys, step-up) and
  `server` + server-admin id.
  """

  require Ash.Query
  alias ReviewRelay.Control.LoginThrottle, as: Row

  @window_ms 15 * 60 * 1000
  @block_ms 15 * 60 * 1000
  @max_failures 10
  @system [actor: ReviewRelay.Actor.system()]

  def max_failures, do: @max_failures

  def key_hash(scope, account) do
    normalized = account |> to_string() |> String.trim() |> String.downcase()
    ReviewRelay.Crypto.sha256_hex("reviewrelay-login:#{scope}:#{normalized}")
  end

  @doc "`%{blocked: boolean, retry_after_seconds: integer}`; an expired window is dropped."
  def status(scope, account) do
    cleanup()
    key = key_hash(scope, account)
    now = now_ms()

    case get(key) do
      nil ->
        %{blocked: false, retry_after_seconds: 0}

      row ->
        blocked_until = row.blocked_until && DateTime.to_unix(row.blocked_until, :millisecond)

        cond do
          blocked_until && blocked_until > now ->
            %{blocked: true, retry_after_seconds: max(1, ceil_div(blocked_until - now, 1000))}

          now - DateTime.to_unix(row.window_started_at, :millisecond) > @window_ms ->
            Ash.destroy(row, @system)
            %{blocked: false, retry_after_seconds: 0}

          true ->
            %{blocked: false, retry_after_seconds: 0}
        end
    end
  end

  @doc "Counts a failure; the tenth within the window blocks. Returns `%{failures, blocked, retry_after_seconds}`."
  def record_failure(scope, account) do
    key = key_hash(scope, account)
    now = DateTime.utc_now()

    {failures, window_started} =
      case get(key) do
        %{} = row ->
          if DateTime.diff(now, row.window_started_at, :millisecond) <= @window_ms,
            do: {(row.failures || 0) + 1, row.window_started_at},
            else: {1, now}

        nil ->
          {1, now}
      end

    blocked_until = if failures >= @max_failures, do: DateTime.add(now, @block_ms, :millisecond)

    Row
    |> Ash.Changeset.for_create(:create, %{
      key_hash: key,
      failures: failures,
      window_started_at: window_started,
      blocked_until: blocked_until,
      updated_at: now
    })
    |> Ash.create!(
      Keyword.merge(@system,
        upsert?: true,
        upsert_fields: [:failures, :window_started_at, :blocked_until, :updated_at]
      )
    )

    %{
      failures: failures,
      blocked: blocked_until != nil,
      retry_after_seconds: if(blocked_until, do: div(@block_ms, 1000), else: 0)
    }
  end

  def clear(scope, account) do
    key = key_hash(scope, account)

    Row
    |> Ash.Query.filter(key_hash == ^key)
    |> Ash.bulk_destroy!(:destroy, %{}, Keyword.merge(@system, strategy: [:atomic, :stream], return_errors?: true))

    :ok
  end

  @doc "German/English feedback for a blocked account (\"Bitte in etwa N Minuten erneut versuchen.\")."
  def retry_detail(retry_after_seconds) do
    minutes = max(1, ceil_div(retry_after_seconds, 60))

    ReviewRelay.UserError.new(
      "Bitte in etwa #{minutes} Minute#{if minutes == 1, do: "", else: "n"} erneut versuchen.",
      "Please try again in about #{minutes} minute#{if minutes == 1, do: "", else: "s"}."
    )
  end

  defp get(key) do
    case Ash.get(Row, key, Keyword.put(@system, :not_found_error?, false)) do
      {:ok, row} -> row
      _ -> nil
    end
  end

  defp cleanup do
    cutoff = DateTime.add(DateTime.utc_now(), -24, :hour)

    Row
    |> Ash.Query.filter(updated_at < ^cutoff)
    |> Ash.bulk_destroy(:destroy, %{}, Keyword.merge(@system, strategy: [:atomic, :stream], return_errors?: false))
  end

  defp now_ms, do: System.system_time(:millisecond)
  defp ceil_div(a, b), do: div(a + b - 1, b)
end
