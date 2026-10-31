defmodule Revadra.Notifications.Notification do
  @moduledoc "Table `notifications` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :revadra,
    domain: Revadra.Notifications,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "notifications"
    repo Revadra.Repo

    references do
      reference :app, on_delete: :delete, index?: false
      reference :review, on_delete: :delete, index?: false
      reference :user, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :telegram_status, "notifications_telegram_status_check_0",
        check: "telegram_status IN('pending','sent','skipped','error')",
        message: "is invalid"
    end

    custom_indexes do
      index ["review_id", "type"], name: "notifications_review_type_idx"
      index ["created_at", "app_id", "type"], name: "notifications_created_idx"
      index ["telegram_status", "created_at"], name: "notifications_telegram_idx"
      index ["push_status", "created_at"], name: "notifications_push_idx"
      index ["email_status", "created_at"], name: "notifications_email_idx"
      index ["user_id", "read_at", "created_at"], name: "notifications_user_idx"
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

    attribute :user_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :type, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :title, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :body, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :review_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :app_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :read_at, :utc_datetime_usec, allow_nil?: true, public?: true

    attribute :email_status, :string,
      allow_nil?: false,
      default: "pending",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :email_error, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :email_sent_at, :utc_datetime_usec, allow_nil?: true, public?: true

    attribute :push_status, :string,
      allow_nil?: false,
      default: "pending",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :push_error, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :push_sent_at, :utc_datetime_usec, allow_nil?: true, public?: true

    attribute :telegram_status, :string,
      allow_nil?: false,
      default: "skipped",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :telegram_error, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :telegram_sent_at, :utc_datetime_usec, allow_nil?: true, public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :app, Revadra.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :review, Revadra.Reviews.Review,
      source_attribute: :review_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :user, Revadra.Accounts.User,
      source_attribute: :user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
