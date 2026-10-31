defmodule ReviewRelay.Notifications.PushSubscription do
  @moduledoc "Table `push_subscriptions` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Notifications,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "push_subscriptions"
    repo ReviewRelay.Repo

    references do
      reference :user, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["user_id"], name: "push_subscriptions_user_idx"
    end

    identity_index_names push_subscriptions_endpoint_unique: "push_subscriptions_endpoint_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    create :subscribe do
      description "Stores the browser push subscription of the actor (upsert by endpoint: moves it to the actor)."
      accept [:user_id, :endpoint, :p256dh, :auth, :user_agent]
      upsert? true
      upsert_identity :push_subscriptions_endpoint_unique
      upsert_fields [:user_id, :p256dh, :auth, :user_agent, :updated_at]
    end

    destroy :unsubscribe do
      description "Removes an own push subscription."
    end
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      forbid_unless ReviewRelay.Policies.Checks.TenantMember
      authorize_if expr(user_id == ^actor(:user_id))
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end

    policy action([:subscribe, :unsubscribe]) do
      authorize_if ReviewRelay.Notifications.Checks.OwnRow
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

    attribute :user_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :endpoint, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :p256dh, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :auth, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :user_agent, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :user, ReviewRelay.Accounts.User,
      source_attribute: :user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :push_subscriptions_endpoint_unique, [:endpoint]
  end
end
