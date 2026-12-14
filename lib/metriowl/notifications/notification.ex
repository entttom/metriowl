defmodule MetriOwl.Notifications.Notification do
  @moduledoc "Table `notifications` (ported from the SQLite schema of the Node.js version; `group_key` added in MetriOwl)."
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Notifications,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "notifications"
    repo MetriOwl.Repo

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
      index ["user_id", "group_key"], name: "notifications_user_group_idx", where: "group_key IS NOT NULL"
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    update :mark_read do
      description "Marks an own notification as read."
      accept []
      change set_attribute(:read_at, &DateTime.utc_now/0)
    end

    update :requeue do
      description "Puts a failed delivery of an own notification back into the queue (email, push or telegram)."
      require_atomic? false
      accept []
      argument :channel, :string, allow_nil?: false

      change fn changeset, _context ->
        case Ash.Changeset.get_argument(changeset, :channel) do
          "email" ->
            Ash.Changeset.force_change_attributes(changeset, %{email_status: "pending", email_error: nil})

          "push" ->
            Ash.Changeset.force_change_attributes(changeset, %{
              push_status: "pending",
              push_error: nil,
              push_sent_at: nil,
              push_attempts: 0
            })

          "telegram" ->
            Ash.Changeset.force_change_attributes(changeset, %{
              telegram_status: "pending",
              telegram_error: nil,
              telegram_sent_at: nil
            })

          _ ->
            Ash.Changeset.add_error(changeset, field: :channel, message: "is invalid")
        end
      end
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

    policy action([:mark_read, :requeue]) do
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
    attribute :type, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :title, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :body, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :review_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :app_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :read_at, :utc_datetime_usec, allow_nil?: true, public?: true

    # Set for notifications that must exist at most once per user (e.g. `report:weekly:2026-11-02`).
    attribute :group_key, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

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

    # Attempts after a busy or unreachable push relay (device push); see `MetriOwl.Notifications.WebPush`.
    attribute :push_attempts, :integer, allow_nil?: false, default: 0, public?: true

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
    belongs_to :app, MetriOwl.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :review, MetriOwl.Reviews.Review,
      source_attribute: :review_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :user, MetriOwl.Accounts.User,
      source_attribute: :user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
