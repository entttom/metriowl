defmodule ReviewRelay.Public.RateLimit do
  @moduledoc """
  Failure counters for public, unauthenticated endpoints (port of `src/lib/public-rate-limit.ts`), stored per tenant
  in `public_rate_limits` (`rate_key`, `attempts`, `window_started_at`, `locked_until`).

  Limits: `:max_attempts` (default 8, 1..10 000), `:window_ms` (default 15 min, 10 s..24 h) and `:lock_ms`
  (default 30 min, 10 s..24 h). Reaching `max_attempts` locks the key for `lock_ms`; an expired window resets it.
  All calls run as the system actor of the tenant (the endpoints are public).
  """

  require Ash.Query
  alias ReviewRelay.Public.PublicRateLimit

  @type status :: %{
          allowed: boolean(),
          attempts: non_neg_integer(),
          max_attempts: pos_integer(),
          retry_after_seconds: non_neg_integer(),
          window_ms: pos_integer(),
          lock_ms: pos_integer()
        }

  @doc "Current status of `rate_key` (an expired window is removed)."
  @spec status(String.t(), String.t(), keyword()) :: status()
  def status(tenant_id, rate_key, limits \\ []) do
    {max_attempts, window_ms, lock_ms} = normalize(limits)

    base = %{
      allowed: true,
      attempts: 0,
      max_attempts: max_attempts,
      retry_after_seconds: 0,
      window_ms: window_ms,
      lock_ms: lock_ms
    }

    now = DateTime.utc_now()

    case get(tenant_id, rate_key) do
      nil ->
        base

      row ->
        cond do
          row.locked_until && DateTime.compare(row.locked_until, now) == :gt ->
            %{base | allowed: false, attempts: row.attempts, retry_after_seconds: seconds_until(row.locked_until, now)}

          DateTime.diff(now, row.window_started_at, :millisecond) >= window_ms ->
            destroy(tenant_id, row)
            base

          true ->
            limited = row.attempts >= max_attempts
            window_end = DateTime.add(row.window_started_at, window_ms, :millisecond)

            %{
              base
              | allowed: not limited,
                attempts: row.attempts,
                retry_after_seconds: if(limited, do: seconds_until(window_end, now), else: 0)
            }
        end
    end
  end

  @doc "Records one failure and returns the new status (unchanged when already limited)."
  @spec record_failure(String.t(), String.t(), keyword()) :: status()
  def record_failure(tenant_id, rate_key, limits \\ []) do
    current = status(tenant_id, rate_key, limits)

    if current.allowed do
      now = DateTime.utc_now()
      attempts = current.attempts + 1
      locked_until = if attempts >= current.max_attempts, do: DateTime.add(now, current.lock_ms, :millisecond)
      # Called inside advisory-lock transactions; there are no notifiers, so notifications are dropped.
      opts = ReviewRelay.Tenancy.system_opts(tenant_id, return_notifications?: true)

      case get(tenant_id, rate_key) do
        nil ->
          PublicRateLimit
          |> Ash.Changeset.for_create(:create, %{
            rate_key: rate_key,
            attempts: attempts,
            window_started_at: now,
            locked_until: locked_until
          })
          |> Ash.create!(opts)

        row ->
          row
          |> Ash.Changeset.for_update(:update, %{attempts: attempts, locked_until: locked_until})
          |> Ash.update!(opts)
      end

      status(tenant_id, rate_key, limits)
    else
      current
    end
  end

  @doc "Removes one counter."
  def clear(tenant_id, rate_key) do
    case get(tenant_id, rate_key) do
      nil -> :ok
      row -> destroy(tenant_id, row)
    end
  end

  @doc "Removes every counter whose key starts with `prefix` (e.g. all per-client counters of one share)."
  def clear_prefix(tenant_id, prefix) when is_binary(prefix) and prefix != "" do
    PublicRateLimit
    |> Ash.Query.filter(contains(rate_key, ^prefix))
    |> Ash.read!(ReviewRelay.Tenancy.system_opts(tenant_id))
    |> Enum.filter(&String.starts_with?(&1.rate_key, prefix))
    |> Enum.each(&destroy(tenant_id, &1))
  end

  defp get(tenant_id, rate_key) do
    Ash.get!(PublicRateLimit, rate_key, ReviewRelay.Tenancy.system_opts(tenant_id, not_found_error?: false))
  end

  defp destroy(tenant_id, row),
    do: Ash.destroy!(row, ReviewRelay.Tenancy.system_opts(tenant_id, return_notifications?: true))

  defp seconds_until(until, now), do: max(1, ceil_div(DateTime.diff(until, now, :millisecond), 1000))

  defp ceil_div(a, b) when a <= 0, do: div(a, b)
  defp ceil_div(a, b), do: div(a + b - 1, b)

  defp normalize(limits) do
    {
      clamp(Keyword.get(limits, :max_attempts, 8), 1, 10_000),
      clamp(Keyword.get(limits, :window_ms, 15 * 60_000), 10_000, 24 * 3_600_000),
      clamp(Keyword.get(limits, :lock_ms, 30 * 60_000), 10_000, 24 * 3_600_000)
    }
  end

  defp clamp(value, min, max), do: value |> max(min) |> min(max)
end
