defmodule Revadra.Notifications.WebhookDelivery do
  @moduledoc "Table `webhook_deliveries` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :revadra,
    domain: Revadra.Notifications,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "webhook_deliveries"
    repo Revadra.Repo

    references do
      reference :endpoint, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :status, "webhook_deliveries_status_check_0",
        check: "status IN('pending','sent','error','dead')",
        message: "is invalid"

      check_constraint :attempts, "webhook_deliveries_attempts_check_1", check: "attempts>=0", message: "is invalid"
    end

    custom_indexes do
      index ["status", "next_attempt_at", "created_at"], name: "webhook_deliveries_pending_idx"
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass Revadra.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if Revadra.Policies.Checks.TenantMember
    end

    policy action_type([:create, :update, :destroy]) do
      authorize_if Revadra.Policies.Checks.TenantAdmin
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

    attribute :endpoint_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :event, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :entity_type, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :entity_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :payload_json, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :status, :string,
      allow_nil?: false,
      default: "pending",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :attempts, :integer, allow_nil?: false, default: 0, public?: true
    attribute :next_attempt_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :error, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
    attribute :sent_at, :utc_datetime_usec, allow_nil?: true, public?: true
  end

  relationships do
    belongs_to :endpoint, Revadra.Notifications.WebhookEndpoint,
      source_attribute: :endpoint_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
