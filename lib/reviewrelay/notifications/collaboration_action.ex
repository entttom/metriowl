defmodule ReviewRelay.Notifications.CollaborationAction do
  @moduledoc "Table `collaboration_actions` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Notifications,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "collaboration_actions"
    repo ReviewRelay.Repo

    references do
      reference :review, on_delete: :delete, index?: false
      reference :channel, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["expires_at", "used_at"], name: "collaboration_actions_expiry_idx"
    end

    identity_index_names collaboration_actions_action_token_hash_unique:
                           "collaboration_actions_action_token_hash_unique"
  end

  field_policies do
    # Security review finding 10: secret columns only for the system actor and tenant admins.
    field_policy [:action_token_hash] do
      authorize_if ReviewRelay.Policies.Checks.SystemActor
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end

    field_policy :* do
      authorize_if always()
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

    attribute :channel_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :review_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :action_token_hash, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :expires_at, :utc_datetime_usec, allow_nil?: false, public?: true
    attribute :used_at, :utc_datetime_usec, allow_nil?: true, public?: true
    create_timestamp :created_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :review, ReviewRelay.Reviews.Review,
      source_attribute: :review_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :channel, ReviewRelay.Notifications.CollaborationChannel,
      source_attribute: :channel_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :collaboration_actions_action_token_hash_unique, [:action_token_hash]
  end
end
