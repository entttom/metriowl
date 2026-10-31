defmodule ReviewRelay.Control.ControlAuditLog do
  @moduledoc "Table `control_audit_log` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Control,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "control_audit_log"
    repo ReviewRelay.Repo

    references do
      reference :tenant, on_delete: :nilify, index?: false
      reference :server_admin, on_delete: :nilify, index?: false
    end

    custom_indexes do
      index ["tenant_id", "created_at DESC"], name: "control_audit_tenant_idx"
      index ["created_at DESC"], name: "control_audit_created_idx"
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if ReviewRelay.Policies.Checks.ServerAdmin
    end

    # Security review finding 10: the control audit log is append-only through `ReviewRelay.ControlAudit.log/2`
    # (system actor); server administrators can read it but never write, change or delete entries.
    policy action_type([:create, :update, :destroy]) do
      forbid_if always()
    end
  end

  attributes do
    attribute :id, :string,
      primary_key?: true,
      allow_nil?: false,
      default: &Ash.UUID.generate/0,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :server_admin_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :action, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :tenant_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :detail, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :tenant, ReviewRelay.Control.Tenant,
      source_attribute: :tenant_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :server_admin, ReviewRelay.Control.ServerAdmin,
      source_attribute: :server_admin_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
