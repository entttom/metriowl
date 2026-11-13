defmodule ReviewRelay.Notifications.NotificationChannelPreference do
  @moduledoc "Table `notification_channel_preferences` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Notifications,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "notification_channel_preferences"
    repo ReviewRelay.Repo

    references do
      reference :user, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :event_type, "notification_channel_preferences_event_type_check_0",
        check:
          "event_type IN('new_review','assigned','mention','draft_ready','publish_error','approval_required','sla_warning','sla_breach','trend_alert','escalation','sales_alert','report','source_error')",
        message: "is invalid"

      check_constraint :channel, "notification_channel_preferences_channel_check_1",
        check: "channel IN('web','email','push','telegram')",
        message: "is invalid"
    end

    custom_indexes do
      index ["user_id", "event_type"], name: "notification_channel_preferences_user_idx"
    end

    identity_index_names notification_channel_preferences_unique: "notification_channel_preferences_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    create :set do
      description "Sets one cell of the own event × channel matrix (upsert)."
      accept [:user_id, :event_type, :channel, :enabled]
      upsert? true
      upsert_identity :notification_channel_preferences_unique
      upsert_fields [:enabled, :updated_at]
    end
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      forbid_unless ReviewRelay.Policies.Checks.TenantMember
      authorize_if expr(user_id == ^actor(:user_id))
    end

    policy action([:set]) do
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
    attribute :event_type, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :channel, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :enabled, :boolean, allow_nil?: false, default: false, public?: true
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
    identity :notification_channel_preferences_unique, [:user_id, :event_type, :channel]
  end
end
