defmodule MetriOwl.Reviews.Review do
  @moduledoc "Table `reviews` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Reviews,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    simple_notifiers: [MetriOwl.Reviews.SignalNotifier]

  postgres do
    table "reviews"
    repo MetriOwl.Repo

    references do
      reference :assigned_user, on_delete: :nilify, index?: false
      reference :app, on_delete: :restrict, index?: false
    end

    check_constraints do
      check_constraint :rating, "reviews_rating_check_0", check: "rating BETWEEN 1 AND 5", message: "is invalid"

      check_constraint :source, "reviews_source_check_1",
        check: "source IN('app_store','google_play')",
        message: "is invalid"

      check_constraint :spam_state, "reviews_spam_state_check_2",
        check: "spam_state IN('unchecked','clean','spam','nonsense','abusive','wrong_app','duplicate')",
        message: "is invalid"

      check_constraint :spam_score, "reviews_spam_score_check_3",
        check: "spam_score IS NULL OR(spam_score>=0 AND spam_score<=1)",
        message: "is invalid"

      check_constraint :edit_version, "reviews_edit_version_check_4", check: "edit_version>=0", message: "is invalid"
    end

    custom_indexes do
      index [
              "app_id",
              "COALESCE(apple_created_at,created_at)",
              "rating",
              "status",
              "sla_due_at",
              "sla_breached_at",
              "app_version",
              "platform",
              "territory",
              "assigned_user_id",
              "(published_response_body IS NOT NULL)",
              "(COALESCE(published_response_body,'')!='')",
              "id"
            ],
            name: "reviews_analytics_cover_idx"

      index ["updated_at"], name: "reviews_published_updated_idx", where: "published_response_body IS NOT NULL"

      index ["app_id", "updated_at"],
        name: "reviews_published_app_updated_idx",
        where: "published_response_body IS NOT NULL"

      index ["created_at"], name: "reviews_notification_pending_idx", where: "notification_generated_at IS NULL"
      index ["updated_at"], name: "reviews_updated_idx"
      index ["status", "COALESCE(apple_created_at,created_at) DESC"], name: "reviews_status_effective_date_idx"
      index ["rating", "COALESCE(apple_created_at,created_at) DESC"], name: "reviews_rating_effective_date_idx"
      index ["app_id", "COALESCE(apple_created_at,created_at) DESC"], name: "reviews_app_effective_date_idx"
      index ["COALESCE(apple_created_at,created_at) DESC"], name: "reviews_effective_date_idx"
      index ["spam_state", "app_id", "created_at"], name: "reviews_spam_idx"
      index ["source", "app_id", "created_at"], name: "reviews_source_idx"
      index ["app_id", "app_version", "apple_created_at"], name: "reviews_version_idx"
      index ["sla_due_at", "sla_breached_at", "status"], name: "reviews_sla_idx"
      index ["assigned_user_id", "status", "created_at"], name: "reviews_assignment_idx"
      index ["status", "snoozed_until"], name: "reviews_status_snooze_idx"

      index ["source", "external_review_id"],
        name: "reviews_source_external_unique",
        unique: true,
        where: "external_review_id IS NOT NULL"
    end

    identity_index_names reviews_apple_unique: "reviews_apple_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass MetriOwl.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      forbid_unless MetriOwl.Policies.Checks.TenantMember
      authorize_if {MetriOwl.Policies.Checks.AccessibleApp, attribute: :app_id}
    end

    policy action_type([:create, :update, :destroy]) do
      forbid_unless MetriOwl.Policies.Checks.TenantEditor
      authorize_if {MetriOwl.Policies.Checks.AccessibleApp, attribute: :app_id}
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

    attribute :app_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :apple_review_id, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :app_store_version_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :app_version, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :platform, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :version_mapped_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :rating, :integer, allow_nil?: false, public?: true
    attribute :title, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :body, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :reviewer_nickname, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :territory, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :apple_created_at, :utc_datetime_usec, allow_nil?: true, public?: true

    attribute :source, :string,
      allow_nil?: false,
      default: "app_store",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :external_review_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :source_locale, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :source_version_code, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :source_updated_at, :utc_datetime_usec, allow_nil?: true, public?: true

    # Device of the reviewer as the store reports it (Google Play: maker, model, Android version). Apple sends none.
    attribute :device, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :spam_state, :string,
      allow_nil?: false,
      default: "unchecked",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :spam_score, :float, allow_nil?: true, public?: true
    attribute :spam_reason, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :detected_language, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :status, :string,
      allow_nil?: false,
      default: "imported",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :snoozed_until, :utc_datetime_usec, allow_nil?: true, public?: true

    attribute :assigned_user_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :assigned_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :edit_version, :integer, allow_nil?: false, default: 0, public?: true
    attribute :notification_generated_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :sla_due_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :sla_warned_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :sla_breached_at, :utc_datetime_usec, allow_nil?: true, public?: true

    attribute :published_response_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :published_response_body, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :published_response_state, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :error, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    has_one :triage_state, MetriOwl.Intelligence.ReviewTriageState,
      destination_attribute: :review_id,
      public?: true

    has_many :label_assignments, MetriOwl.Reviews.ReviewLabelAssignment,
      destination_attribute: :review_id,
      public?: true

    has_many :drafts, MetriOwl.Reviews.ReviewDraft, destination_attribute: :review_id, public?: true
    has_many :notes, MetriOwl.Reviews.ReviewNote, destination_attribute: :review_id, public?: true

    belongs_to :assigned_user, MetriOwl.Accounts.User,
      source_attribute: :assigned_user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :app, MetriOwl.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  calculations do
    calculate :effective_date,
              :utc_datetime_usec,
              expr(fragment("COALESCE(?, ?)", apple_created_at, created_at))
  end

  identities do
    identity :reviews_apple_unique, [:apple_review_id]
  end
end
