defmodule ReviewRelay.Reviews.ReviewDetailRequest do
  @moduledoc "Table `review_detail_requests` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Reviews,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "review_detail_requests"
    repo ReviewRelay.Repo

    references do
      reference :created_by_user, on_delete: :nilify, index?: false
      reference :draft, on_delete: :nilify, index?: false
      reference :review, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :state, "review_detail_requests_state_check_0",
        check: "state IN ('drafted','published','answered','closed')",
        message: "is invalid"
    end

    custom_indexes do
      index ["review_id", "created_at DESC"], name: "review_detail_requests_review_idx"
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      forbid_unless ReviewRelay.Policies.Checks.TenantMember
      authorize_if ReviewRelay.Reviews.Checks.AccessibleReview
    end

    # Creating rows is only possible through the Reviews domain functions, which check the review's app first.
    policy action_type(:create) do
      authorize_if ReviewRelay.Policies.Checks.TenantEditor
    end

    policy action_type([:update, :destroy]) do
      forbid_unless ReviewRelay.Policies.Checks.TenantEditor
      authorize_if ReviewRelay.Reviews.Checks.AccessibleReview
    end

    # Security review finding 10: rows created by a user are attributed to that user only.
    policy action_type(:create) do
      authorize_if {ReviewRelay.Policies.Checks.OwnRowOnCreate, attribute: :created_by_user_id}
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
    attribute :draft_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :question, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :missing_field, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :state, :string,
      allow_nil?: false,
      default: "drafted",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :created_by_user_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :created_by_user, ReviewRelay.Accounts.User,
      source_attribute: :created_by_user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :draft, ReviewRelay.Reviews.ReviewDraft,
      source_attribute: :draft_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :review, ReviewRelay.Reviews.Review,
      source_attribute: :review_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
