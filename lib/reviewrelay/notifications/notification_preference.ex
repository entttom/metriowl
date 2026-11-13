defmodule ReviewRelay.Notifications.NotificationPreference do
  @moduledoc """
  Table `notification_preferences` (ported from the SQLite schema of the Node.js version). Added in ReviewRelay:
  `new_review_push_max_rating` (push only for new reviews up to this rating), `muted_app_ids_json` (JSON list of
  app ids whose hints and reports are not created) and the report toggles `report_weekly_enabled`,
  `report_brief_enabled`, `report_sales_enabled`.
  """
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Notifications,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "notification_preferences"
    repo ReviewRelay.Repo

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

      check_constraint :new_review_push_max_rating, "notification_preferences_new_review_push_max_rating_check",
        check: "new_review_push_max_rating BETWEEN 1 AND 5",
        message: "is invalid"
    end

    identity_index_names notification_preferences_user_unique: "notification_preferences_user_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    create :save_own do
      description "Saves the own notification preferences (upsert per user)."

      accept [
        :user_id,
        :web_enabled,
        :email_enabled,
        :push_enabled,
        :telegram_enabled,
        :email_digest_enabled,
        :digest_hour,
        :timezone,
        :quiet_hours_enabled,
        :quiet_start,
        :quiet_end,
        :critical_bypass_quiet_hours,
        :new_review_enabled,
        :new_review_max_rating,
        :assignment_enabled,
        :mention_enabled,
        :publish_error_enabled,
        :approval_required_enabled,
        :sla_enabled,
        :new_review_push_max_rating,
        :muted_app_ids_json,
        :report_weekly_enabled,
        :report_brief_enabled,
        :report_sales_enabled
      ]

      upsert? true
      upsert_identity :notification_preferences_user_unique

      upsert_fields [
        :web_enabled,
        :email_enabled,
        :push_enabled,
        :telegram_enabled,
        :email_digest_enabled,
        :digest_hour,
        :timezone,
        :quiet_hours_enabled,
        :quiet_start,
        :quiet_end,
        :critical_bypass_quiet_hours,
        :new_review_enabled,
        :new_review_max_rating,
        :assignment_enabled,
        :mention_enabled,
        :publish_error_enabled,
        :approval_required_enabled,
        :sla_enabled,
        :new_review_push_max_rating,
        :muted_app_ids_json,
        :report_weekly_enabled,
        :report_brief_enabled,
        :report_sales_enabled,
        :updated_at
      ]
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

    policy action([:save_own]) do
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
    attribute :new_review_push_max_rating, :integer, allow_nil?: false, default: 2, public?: true

    attribute :muted_app_ids_json, :string,
      allow_nil?: false,
      default: "[]",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :report_weekly_enabled, :boolean, allow_nil?: false, default: true, public?: true
    attribute :report_brief_enabled, :boolean, allow_nil?: false, default: true, public?: true
    attribute :report_sales_enabled, :boolean, allow_nil?: false, default: true, public?: true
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
    identity :notification_preferences_user_unique, [:user_id]
  end
end
