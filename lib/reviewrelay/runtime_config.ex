defmodule ReviewRelay.RuntimeConfig do
  @moduledoc """
  Server runtime settings (`src/lib/runtime-config.ts`). The only key is the store poll interval
  (default 300 s, clamped 60–86400). It lives in the `runtime_settings` singleton in `public` and is re-read by
  the workers on every pass. POLL_INTERVAL_SECONDS is the fallback before a value was saved.
  """

  alias ReviewRelay.Control.RuntimeSetting

  @min 60
  @max 86_400

  def poll_interval_seconds do
    case Ash.get(RuntimeSetting, 1, actor: ReviewRelay.Actor.system(), not_found_error?: false) do
      {:ok, %{poll_interval_seconds: value}} -> clamp(value)
      _ -> env_default()
    end
  end

  def save_poll_interval(seconds) when is_integer(seconds) do
    RuntimeSetting
    |> Ash.Changeset.for_create(:create, %{id: 1, poll_interval_seconds: clamp(seconds)})
    |> Ash.create(
      actor: ReviewRelay.Actor.system(),
      upsert?: true,
      upsert_fields: [:poll_interval_seconds, :updated_at]
    )
  end

  def clamp(value) when is_integer(value), do: value |> max(@min) |> min(@max)
  def clamp(_), do: 300

  defp env_default do
    case Integer.parse(System.get_env("POLL_INTERVAL_SECONDS") || "") do
      {value, ""} -> clamp(value)
      _ -> 300
    end
  end
end
