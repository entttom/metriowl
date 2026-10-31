defmodule Revadra.Telegram.Bots do
  @moduledoc """
  Telegram bot pollers (owner: Notifications).

  Contract stub created by the foundation (phase 1). The owning area replaces the bodies; other areas only call
  the documented functions.
  """

  @doc "Starts/stops one poller per enabled bot of the given enabled tenants (called every 10–30 s by the scheduler)."
  def reconcile(_tenant_ids), do: :ok
end
