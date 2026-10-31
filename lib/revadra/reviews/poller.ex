defmodule Revadra.Reviews.Poller do
  @moduledoc """
  Store polling per tenant (owner: Reviews). Called by the scheduler when the poll interval is due.

  Contract stub created by the foundation (phase 1). The owning area replaces the bodies; other areas only call
  the documented functions.
  """

  @doc "One poll pass: due snoozes, publish reconciliation, App Store, Google Play, version mapping. Returns `{:ok, summary_map}`."
  def poll_tenant(_tenant_id, _opts \\ []), do: {:ok, %{}}

  @doc "Release-notes sync (every 6 h, right after a poll)."
  def sync_release_notes(_tenant_id), do: {:ok, %{}}
end
