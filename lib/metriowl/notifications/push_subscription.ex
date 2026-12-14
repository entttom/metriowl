defmodule MetriOwl.Notifications.PushSubscription do
  @moduledoc """
  Table `push_subscriptions` (ported from the SQLite schema of the Node.js version): push targets of a user. `kind`
  "web" is a browser subscription; `kind` "device" is the relay address of a device signed in with a MetriOwl app
  (`device_id` = `MetriOwl.Auth.OAuth.Device`, at most one per device), with an optional second relay address for
  the silent refresh signals of the widgets (`signal_endpoint`, topics, pending flag, last signal).
  """
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Notifications,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "push_subscriptions"
    repo MetriOwl.Repo

    references do
      reference :user, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["user_id"], name: "push_subscriptions_user_idx"
    end

    identity_index_names push_subscriptions_endpoint_unique: "push_subscriptions_endpoint_unique",
                         push_subscriptions_device_unique: "push_subscriptions_device_unique"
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
    bypass MetriOwl.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      forbid_unless MetriOwl.Policies.Checks.TenantMember
      authorize_if expr(user_id == ^actor(:user_id))
      authorize_if MetriOwl.Policies.Checks.TenantAdmin
    end

    policy action([:subscribe, :unsubscribe]) do
      authorize_if MetriOwl.Notifications.Checks.OwnRow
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

    attribute :kind, :string,
      allow_nil?: false,
      default: "web",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :device_id, :string, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :platform, :string, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :signal_endpoint, :string, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :signal_topics, {:array, :string}, allow_nil?: false, default: [], public?: true
    attribute :signal_pending, :boolean, allow_nil?: false, default: false, public?: true
    attribute :signal_sent_at, :utc_datetime_usec, public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :user, MetriOwl.Accounts.User,
      source_attribute: :user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :push_subscriptions_endpoint_unique, [:endpoint]
    identity :push_subscriptions_device_unique, [:device_id]
  end
end
