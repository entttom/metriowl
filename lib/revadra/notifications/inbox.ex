defmodule Revadra.Notifications.Inbox do
  @moduledoc """
  In-app notifications (owner: Notifications).

  Contract stub created by the foundation (phase 1). The owning area replaces the bodies; other areas only call
  the documented functions.
  """

  @doc "Unread notifications of the actor (web channel enabled)."
  def unread_count(_actor), do: 0
end
