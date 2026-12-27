defmodule MetriOwl.Support.RateLimit do
  @moduledoc """
  Rate limits of the app endpoints (design 5 of `add-in-app-support`), counted with the same in-memory fixed-window
  counters as the machine endpoints (`MetriOwl.MachineRateLimit`, Hammer/ETS; per node). Blocked (shadow-banned)
  installations pass through the same limits, so their answers never differ.

  | Bucket | Key | Default |
  |---|---|---|
  | `:conversations` | installation | 5 per day |
  | `:messages` | installation | 30 per hour |
  | `:attachments` | installation (counted per image) | 20 per day |
  | `:register` | app key | 600 per minute |
  | `:state` | installation | 120 per hour |
  | `:push_token` | installation | 30 per hour |
  | `:receipts` | installation | 120 per hour |
  | `:anonymous_receipts` | app key (no installation is known) | 1200 per minute |

  Per message at most #{5} images of at most 8 MB each (`max_images/0`, `max_image_bytes/0`). The limits can be changed
  with `config :metriowl, MetriOwl.Support.RateLimit, messages: {limit, window_ms}` (tests use this).
  The generic per-IP and per-key limits of `MetriOwlWeb.Plugs.MachineRateLimit` apply to the paths as well.
  """

  alias MetriOwl.MachineRateLimit

  @minute 60_000
  @hour 3_600_000
  @day 86_400_000

  @defaults %{
    conversations: {5, @day},
    messages: {30, @hour},
    attachments: {20, @day},
    register: {600, @minute},
    state: {120, @hour},
    push_token: {30, @hour},
    receipts: {120, @hour},
    anonymous_receipts: {1200, @minute}
  }

  @max_images 5
  @max_image_bytes 8_000_000

  @type bucket ::
          :conversations
          | :messages
          | :attachments
          | :register
          | :state
          | :push_token
          | :receipts
          | :anonymous_receipts

  @doc "Maximum number of images per message."
  def max_images, do: @max_images

  @doc "Maximum size of one image in bytes."
  def max_image_bytes, do: @max_image_bytes

  @doc "Limit and window (ms) of a bucket, with the configured overrides."
  @spec limit(bucket()) :: {pos_integer(), pos_integer()}
  def limit(bucket) do
    overrides = Application.get_env(:metriowl, __MODULE__, [])
    Keyword.get(overrides, bucket, Map.fetch!(@defaults, bucket))
  end

  @doc """
  Counts `count` uses of a bucket for `key` (an installation id or key id, scoped by the caller).
  `:ok` or `{:error, retry_after_seconds}`. A call that would exceed the limit counts nothing: a user who is refused
  with a 5-image message can still send a 1-image message that fits.
  """
  @spec check(bucket(), String.t(), pos_integer()) :: :ok | {:error, pos_integer()}
  def check(bucket, key, count \\ 1) when is_binary(key) and count >= 1 do
    {limit, window_ms} = limit(bucket)
    name = "support:#{bucket}:#{key}"

    if MachineRateLimit.get(name, window_ms) + count > limit do
      {:error, retry_after(name, window_ms)}
    else
      case MachineRateLimit.hit(name, window_ms, limit, count) do
        {:allow, _} -> :ok
        {:deny, _} -> {:error, retry_after(name, window_ms)}
      end
    end
  end

  defp retry_after(name, window_ms) do
    ms = MachineRateLimit.expires_at(name, window_ms) - System.system_time(:millisecond)
    max(div(ms + 999, 1000), 1)
  end
end
