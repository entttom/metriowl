defmodule ReviewRelay.ControlAudit do
  @moduledoc "Server-level audit log (`control_audit_log`), written for every server-admin and tenant lifecycle action."

  alias ReviewRelay.Control.ControlAuditLog

  @doc "Options: `:server_admin_id`, `:tenant_id`, `:detail` (term, stored as JSON)."
  def log(action, opts \\ []) when is_binary(action) do
    ControlAuditLog
    |> Ash.Changeset.for_create(:create, %{
      action: action,
      server_admin_id: opts[:server_admin_id],
      tenant_id: opts[:tenant_id],
      detail: if(is_nil(opts[:detail]), do: nil, else: Jason.encode!(opts[:detail]))
    })
    |> Ash.create(actor: ReviewRelay.Actor.system())
  end
end
