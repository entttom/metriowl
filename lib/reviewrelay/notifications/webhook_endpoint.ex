defmodule ReviewRelay.Notifications.WebhookEndpoint do
  @moduledoc "Table `webhook_endpoints` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Notifications,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "webhook_endpoints"
    repo ReviewRelay.Repo

    references do
      reference :app, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :failure_count, "webhook_endpoints_failure_count_check_1",
        check: "failure_count>=0",
        message: "is invalid"
    end

    custom_indexes do
      index ["enabled", "app_id"], name: "webhook_endpoints_enabled_idx"
    end
  end

  field_policies do
    # Security review finding 10: secret columns only for the system actor and tenant admins.
    field_policy [:url_encrypted, :secret_encrypted] do
      authorize_if ReviewRelay.Policies.Checks.SystemActor
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end

    field_policy :* do
      authorize_if always()
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    create :save do
      description "Creates a webhook endpoint (admin). URL and secret are encrypted; a blank secret is generated."
      accept [:app_id, :name, :enabled]
      argument :url, :string, sensitive?: true, constraints: [allow_empty?: true, trim?: false]
      argument :events, {:array, :string}, default: []
      argument :secret, :string, sensitive?: true, constraints: [allow_empty?: true, trim?: false]
      change ReviewRelay.Notifications.Changes.WebhookFields

      change {ReviewRelay.Notifications.Changes.EncryptSecret,
              argument: :secret, attribute: :secret_encrypted, generate: &ReviewRelay.Crypto.random_webhook_secret/0}

      change {ReviewRelay.Notifications.Changes.Audit, event: "webhook.created", entity_type: "webhook"}
    end

    update :edit do
      description "Updates a webhook endpoint (admin). A blank secret keeps the stored one."
      require_atomic? false
      accept [:app_id, :name, :enabled]
      argument :url, :string, sensitive?: true, constraints: [allow_empty?: true, trim?: false]
      argument :events, {:array, :string}, default: []
      argument :secret, :string, sensitive?: true, constraints: [allow_empty?: true, trim?: false]
      change ReviewRelay.Notifications.Changes.WebhookFields
      change {ReviewRelay.Notifications.Changes.EncryptSecret, argument: :secret, attribute: :secret_encrypted}
      change {ReviewRelay.Notifications.Changes.Audit, event: "webhook.updated", entity_type: "webhook"}
    end

    destroy :remove do
      description "Deletes a webhook endpoint (admin)."
      require_atomic? false
      change {ReviewRelay.Notifications.Changes.Audit, event: "webhook.deleted", entity_type: "webhook"}
    end
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end

    policy action([:save, :edit, :remove]) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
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

    attribute :app_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :name, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :url_encrypted, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :secret_encrypted, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :events_json, :string,
      allow_nil?: false,
      default: "[]",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :enabled, :boolean, allow_nil?: false, default: true, public?: true
    attribute :failure_count, :integer, allow_nil?: false, default: 0, public?: true
    attribute :last_error, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :last_delivery_at, :utc_datetime_usec, allow_nil?: true, public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :app, ReviewRelay.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
