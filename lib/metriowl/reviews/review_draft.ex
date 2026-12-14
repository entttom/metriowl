defmodule MetriOwl.Reviews.ReviewDraft do
  @moduledoc "Table `review_drafts` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Reviews,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    simple_notifiers: [MetriOwl.Reviews.SignalNotifier]

  postgres do
    table "review_drafts"
    repo MetriOwl.Repo

    references do
      reference :approved_by_user, on_delete: :nilify, index?: false
      reference :approval_requested_by_user, on_delete: :nilify, index?: false
      reference :created_by_user, on_delete: :nilify, index?: false
      reference :parent_draft, on_delete: :nilify, index?: false
      reference :review, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :version_number, "review_drafts_version_number_check_0",
        check: "version_number>=0",
        message: "is invalid"
    end

    custom_indexes do
      index ["created_at"], name: "review_drafts_created_idx"
      index ["updated_at"], name: "review_drafts_updated_idx"
      index ["review_id", "version_number"], name: "review_drafts_review_version_idx"
      index ["telegram_chat_id", "telegram_message_id"], name: "review_drafts_message_idx"
    end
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
      authorize_if MetriOwl.Reviews.Checks.AccessibleReview
    end

    # Creating rows is only possible through the Reviews domain functions, which check the review's app first.
    policy action_type(:create) do
      authorize_if MetriOwl.Policies.Checks.TenantEditor
    end

    policy action_type([:update, :destroy]) do
      forbid_unless MetriOwl.Policies.Checks.TenantEditor
      authorize_if MetriOwl.Reviews.Checks.AccessibleReview
    end

    # Security review finding 10: rows created by a user are attributed to that user only.
    policy action_type(:create) do
      authorize_if {MetriOwl.Policies.Checks.OwnRowOnCreate, attribute: :created_by_user_id}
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

    attribute :review_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :body, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :human_instruction, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :status, :string,
      allow_nil?: false,
      default: "draft",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :version_number, :integer, allow_nil?: false, default: 1, public?: true

    attribute :parent_draft_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :source, :string,
      allow_nil?: false,
      default: "unknown",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :telegram_message_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :telegram_chat_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :created_by_user_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :approval_requested_by_user_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :approval_requested_at, :utc_datetime_usec, allow_nil?: true, public?: true

    attribute :approved_by_user_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :approved_at, :utc_datetime_usec, allow_nil?: true, public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :approved_by_user, MetriOwl.Accounts.User,
      source_attribute: :approved_by_user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :approval_requested_by_user, MetriOwl.Accounts.User,
      source_attribute: :approval_requested_by_user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :created_by_user, MetriOwl.Accounts.User,
      source_attribute: :created_by_user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :parent_draft, MetriOwl.Reviews.ReviewDraft,
      source_attribute: :parent_draft_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :review, MetriOwl.Reviews.Review,
      source_attribute: :review_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
