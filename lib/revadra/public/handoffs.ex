defmodule Revadra.Public.Handoffs do
  @moduledoc """
  Support hand-off links (owner: Public, port of src/lib/support-handoff.ts).

  Contract stub created by the foundation (phase 1). The owning area replaces the bodies; other areas only call
  the documented functions.
  """

  @doc "Creates a one-time help link for a review. Returns `{:ok, %{url, display_code, handoff}}`."
  def create_link(_tenant_id, _actor, _review_id, _ttl_days \\ 14), do: {:error, :not_implemented}

  @doc "Telemetry sync (Sentry/Crashlytics) every 15 minutes."
  def sync_telemetry(_tenant_id), do: {:ok, %{}}
end
