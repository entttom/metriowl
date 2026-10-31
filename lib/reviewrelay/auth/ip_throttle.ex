defmodule ReviewRelay.Auth.IpThrottle do
  @moduledoc """
  Per-IP limits on top of the per-account throttle (`src/lib/login-throttle.ts`, table `ip_throttles`).

  Fixed 10-minute windows keyed by `sha256_hex("reviewrelay-ip:<bucket>:<ip>")`. Failure-counted buckets (`login`, `mfa`,
  `passkey`, `step-up`) only count failed attempts; request-counted buckets (`passkey-options`, `oidc-start`) count
  every request (`consume/2`). An unknown client address (`nil`) is never limited: a shared "unknown" bucket would let
  one client lock everybody out.
  """

  require Ash.Query
  alias ReviewRelay.Control.IpThrottle, as: Row

  @limits %{
    "login" => %{max: 30, window_ms: 10 * 60_000},
    "mfa" => %{max: 30, window_ms: 10 * 60_000},
    "passkey" => %{max: 30, window_ms: 10 * 60_000},
    "passkey-options" => %{max: 60, window_ms: 10 * 60_000},
    "oidc-start" => %{max: 60, window_ms: 10 * 60_000},
    "step-up" => %{max: 20, window_ms: 10 * 60_000}
  }
  @system [actor: ReviewRelay.Actor.system()]

  def limits, do: @limits
  def limit(bucket), do: Map.fetch!(@limits, bucket)

  def key_hash(bucket, ip), do: ReviewRelay.Crypto.sha256_hex("reviewrelay-ip:#{bucket}:#{ip}")

  @doc "`%{blocked: boolean, retry_after_seconds: integer}` for a bucket and client address."
  def status(_bucket, nil), do: %{blocked: false, retry_after_seconds: 0}

  def status(bucket, ip) do
    %{max: max, window_ms: window} = limit(bucket)
    now = System.system_time(:millisecond)
    if :rand.uniform() < 0.02, do: prune()

    case get(key_hash(bucket, ip)) do
      %{hits: hits, window_started_at: started} ->
        started_ms = DateTime.to_unix(started, :millisecond)

        if now - started_ms >= window or hits < max,
          do: %{blocked: false, retry_after_seconds: 0},
          else: %{blocked: true, retry_after_seconds: max(1, div(started_ms + window - now + 999, 1000))}

      nil ->
        %{blocked: false, retry_after_seconds: 0}
    end
  end

  @doc "Counts one attempt (a failure, or a request for request-counted buckets)."
  def record(_bucket, nil), do: :ok

  def record(bucket, ip) do
    %{window_ms: window} = limit(bucket)
    key = key_hash(bucket, ip)

    ReviewRelay.KeyLock.with_lock("ip-throttle-row:" <> key, fn ->
      now = DateTime.utc_now()

      {hits, started} =
        case get(key) do
          %{hits: hits, window_started_at: started} ->
            if DateTime.diff(now, started, :millisecond) >= window, do: {1, now}, else: {hits + 1, started}

          nil ->
            {1, now}
        end

      Row
      |> Ash.Changeset.for_create(:create, %{key_hash: key, hits: hits, window_started_at: started, updated_at: now})
      |> Ash.create!(Keyword.merge(@system, upsert?: true, upsert_fields: [:hits, :window_started_at, :updated_at]))
    end)

    :ok
  end

  @doc "Request-counted buckets: check and count in one step."
  def consume(bucket, ip) do
    state = status(bucket, ip)
    unless state.blocked, do: record(bucket, ip)
    state
  end

  @doc "German/English feedback for a blocked address."
  def feedback(retry_after_seconds) do
    minutes = max(1, div(retry_after_seconds + 59, 60))

    {ReviewRelay.UserError.new(
       "Zu viele Anmeldeversuche von dieser Netzwerkadresse.",
       "Too many sign-in attempts from this network address."
     ),
     ReviewRelay.UserError.new(
       "Bitte in etwa #{minutes} Minute#{if minutes == 1, do: "", else: "n"} erneut versuchen.",
       "Please try again in about #{minutes} minute#{if minutes == 1, do: "", else: "s"}."
     )}
  end

  defp get(key) do
    case Ash.get(Row, key, Keyword.put(@system, :not_found_error?, false)) do
      {:ok, row} -> row
      _ -> nil
    end
  end

  defp prune do
    cutoff = DateTime.add(DateTime.utc_now(), -24, :hour)

    Row
    |> Ash.Query.filter(updated_at < ^cutoff)
    |> Ash.bulk_destroy(:destroy, %{}, Keyword.merge(@system, strategy: [:atomic, :stream], return_errors?: false))
  end
end
