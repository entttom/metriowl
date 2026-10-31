defmodule ReviewRelay.Accounts.AuditLog do
  @moduledoc "Table `audit_logs` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Accounts,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "audit_logs"
    repo ReviewRelay.Repo

    references do
      reference :user, on_delete: :nilify, index?: false
    end

    custom_indexes do
      index ["event", "entity_type", "entity_id", "created_at"], name: "audit_logs_event_entity_idx"
      index ["user_id", "created_at"], name: "audit_logs_user_idx"
      index ["entity_type", "entity_id", "created_at"], name: "audit_logs_entity_idx"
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
      # Security review finding 10: the audit log is admin-only.
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end

    policy action_type([:create, :update, :destroy]) do
      forbid_if always()
    end
  end

  multitenancy do
    strategy :context
  end

  attributes do
    attribute :id, :string,
      primary_key?: true,
      allow_nil?: false,
      default: &Ash.UUID.generate/0,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :event, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :entity_type, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :entity_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :detail, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :actor, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :user_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :user, ReviewRelay.Accounts.User,
      source_attribute: :user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
