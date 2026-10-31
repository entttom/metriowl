defmodule Revadra.Notifications.NotificationPreference do
  @moduledoc "Table `notification_preferences` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :revadra,
    domain: Revadra.Notifications,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "notification_preferences"
    repo Revadra.Repo

    references do
      reference :user, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :digest_hour, "notification_preferences_digest_hour_check_1",
        check: "digest_hour BETWEEN 0 AND 23",
        message: "is invalid"

      check_constraint :new_review_max_rating, "notification_preferences_new_review_max_rating_check_3",
        check: "new_review_max_rating BETWEEN 1 AND 5",
        message: "is invalid"
    end

    identity_index_names notification_preferences_user_unique: "notification_preferences_user_unique"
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

    attribute :user_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :web_enabled, :boolean, allow_nil?: false, default: true, public?: true
    attribute :email_enabled, :boolean, allow_nil?: false, default: false, public?: true
    attribute :push_enabled, :boolean, allow_nil?: false, default: false, public?: true
    attribute :telegram_enabled, :boolean, allow_nil?: false, default: false, public?: true
    attribute :email_digest_enabled, :boolean, allow_nil?: false, default: false, public?: true
    attribute :digest_hour, :integer, allow_nil?: false, default: 8, public?: true

    attribute :timezone, :string,
      allow_nil?: false,
      default: "Europe/Vienna",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :quiet_hours_enabled, :boolean, allow_nil?: false, default: false, public?: true

    attribute :quiet_start, :string,
      allow_nil?: false,
      default: "22:00",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :quiet_end, :string,
      allow_nil?: false,
      default: "07:00",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :critical_bypass_quiet_hours, :boolean, allow_nil?: false, default: false, public?: true
    attribute :last_digest_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :new_review_enabled, :boolean, allow_nil?: false, default: true, public?: true
    attribute :new_review_max_rating, :integer, allow_nil?: false, default: 5, public?: true
    attribute :assignment_enabled, :boolean, allow_nil?: false, default: true, public?: true
    attribute :mention_enabled, :boolean, allow_nil?: false, default: true, public?: true
    attribute :publish_error_enabled, :boolean, allow_nil?: false, default: true, public?: true
    attribute :approval_required_enabled, :boolean, allow_nil?: false, default: true, public?: true
    attribute :sla_enabled, :boolean, allow_nil?: false, default: true, public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :user, Revadra.Accounts.User,
      source_attribute: :user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :notification_preferences_user_unique, [:user_id]
  end
end
