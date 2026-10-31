defmodule ReviewRelay.Reviews.ReviewRevision do
  @moduledoc "Table `review_revisions` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Reviews,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "review_revisions"
    repo ReviewRelay.Repo

    references do
      reference :review, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :previous_rating, "review_revisions_previous_rating_check_0",
        check: "previous_rating BETWEEN 1 AND 5",
        message: "is invalid"

      check_constraint :new_rating, "review_revisions_new_rating_check_1",
        check: "new_rating BETWEEN 1 AND 5",
        message: "is invalid"
    end

    custom_indexes do
      index ["detected_at"], name: "review_revisions_detected_idx"
      index ["review_id", "detected_at"], name: "review_revisions_review_idx"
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
    attribute :previous_rating, :integer, allow_nil?: false, public?: true
    attribute :new_rating, :integer, allow_nil?: false, public?: true
    attribute :previous_title, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :new_title, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :previous_body, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :new_body, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :previous_reviewer_nickname, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :new_reviewer_nickname, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :changed_fields, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :detected_at, :utc_datetime_usec, allow_nil?: false, public?: true
  end

  relationships do
    belongs_to :review, ReviewRelay.Reviews.Review,
      source_attribute: :review_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
