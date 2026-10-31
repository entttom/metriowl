defmodule ReviewRelay.Reviews.ReviewLabelAssignment do
  @moduledoc "Table `review_label_assignments` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Reviews,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "review_label_assignments"
    repo ReviewRelay.Repo

    references do
      reference :created_by_user, on_delete: :nilify, index?: false
      reference :label, on_delete: :delete, index?: false
      reference :review, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["label_id", "review_id"], name: "review_label_assignments_label_idx"
      index ["review_id"], name: "review_label_assignments_review_idx"
    end

    identity_index_names review_label_assignments_unique: "review_label_assignments_unique"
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
    attribute :label_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :source, :string,
      allow_nil?: false,
      default: "manual",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :created_by_user_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    create_timestamp :created_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :created_by_user, ReviewRelay.Accounts.User,
      source_attribute: :created_by_user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :label, ReviewRelay.AI.ReviewLabel,
      source_attribute: :label_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :review, ReviewRelay.Reviews.Review,
      source_attribute: :review_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :review_label_assignments_unique, [:review_id, :label_id]
  end
end
