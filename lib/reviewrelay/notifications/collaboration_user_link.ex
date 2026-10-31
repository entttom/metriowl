defmodule ReviewRelay.Notifications.CollaborationUserLink do
  @moduledoc "Table `collaboration_user_links` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Notifications,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "collaboration_user_links"
    repo ReviewRelay.Repo

    references do
      reference :user, on_delete: :delete, index?: false
      reference :channel, on_delete: :delete, index?: false
    end

    identity_index_names collaboration_user_links_unique: "collaboration_user_links_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    create :link do
      description "Links an external Slack/Teams user id to a user of the tenant (admin; upsert per channel)."
      accept [:channel_id, :external_user_id, :user_id]
      upsert? true
      upsert_identity :collaboration_user_links_unique
      upsert_fields [:user_id]
    end

    destroy :remove do
      description "Removes a link (admin)."
    end
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end

    policy action([:link, :remove]) do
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

    attribute :external_user_id, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :user_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :user, ReviewRelay.Accounts.User,
      source_attribute: :user_id,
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
    identity :collaboration_user_links_unique, [:channel_id, :external_user_id]
  end
end
