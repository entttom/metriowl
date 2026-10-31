defmodule Revadra.Notifications.Escalations do
  @moduledoc """
  Review escalations (owner: Notifications, port of src/lib/escalations.ts).

  Contract stub created by the foundation (phase 1). The owning area replaces the bodies; other areas only call
  the documented functions.
  """

  @doc "Creates an escalation (`kind` support|development, `note`), optional support mail / GitHub issue. Returns `{:ok, escalation}`."
  def create(_tenant_id, _actor, _review, _kind, _note), do: {:error, :not_implemented}

  def resolve(_tenant_id, _actor, _escalation_id), do: {:error, :not_implemented}
end
