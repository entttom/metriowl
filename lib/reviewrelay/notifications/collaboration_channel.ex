defmodule ReviewRelay.Notifications.CollaborationChannel do
  @moduledoc "Table `collaboration_channels` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Notifications,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "collaboration_channels"
    repo ReviewRelay.Repo

    references do
      reference :app, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :kind, "collaboration_channels_kind_check_0",
        check: "kind IN('slack','teams')",
        message: "is invalid"
    end

    custom_indexes do
      index ["enabled", "kind", "app_id"], name: "collaboration_channels_enabled_idx"
    end
  end

  field_policies do
    # Security review finding 10: secret columns only for the system actor and tenant admins.
    field_policy [:webhook_encrypted, :signing_secret_encrypted] do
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
      description "Creates a Slack/Teams channel (admin). The webhook URL and signing secret are encrypted."
      accept [:app_id, :kind, :name, :enabled]
      argument :webhook, :string, sensitive?: true, constraints: [allow_empty?: true, trim?: false]
      argument :signing_secret, :string, sensitive?: true, constraints: [allow_empty?: true, trim?: false]
      change ReviewRelay.Notifications.Changes.CollaborationChannelFields
    end

    update :edit do
      description "Updates a Slack/Teams channel (admin). A blank signing secret keeps the stored one."
      require_atomic? false
      accept [:app_id, :kind, :name, :enabled]
      argument :webhook, :string, sensitive?: true, constraints: [allow_empty?: true, trim?: false]
      argument :signing_secret, :string, sensitive?: true, constraints: [allow_empty?: true, trim?: false]
      change ReviewRelay.Notifications.Changes.CollaborationChannelFields
    end

    destroy :remove do
      description "Deletes a Slack/Teams channel (admin)."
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
    attribute :kind, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :name, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :webhook_encrypted, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :signing_secret_encrypted, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :enabled, :boolean, allow_nil?: false, default: true, public?: true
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
