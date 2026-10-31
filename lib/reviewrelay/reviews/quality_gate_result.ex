defmodule ReviewRelay.Reviews.QualityGateResult do
  @moduledoc "Table `quality_gate_results` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Reviews,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "quality_gate_results"
    repo ReviewRelay.Repo

    references do
      reference :overridden_by_user, on_delete: :nilify, index?: false
      reference :review, on_delete: :delete, index?: false
      reference :draft, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :status, "quality_gate_results_status_check_0",
        check: "status IN('pass','warning','block')",
        message: "is invalid"
    end

    custom_indexes do
      index ["review_id", "checked_at DESC"], name: "quality_gate_results_review_idx"
      index ["draft_id", "checked_at DESC"], name: "quality_gate_results_draft_idx"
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

    attribute :draft_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :review_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :status, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :issues_json, :string,
      allow_nil?: false,
      default: "[]",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :model, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :checked_at, :utc_datetime_usec, allow_nil?: false, public?: true

    attribute :overridden_by_user_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :override_reason, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :overridden_at, :utc_datetime_usec, allow_nil?: true, public?: true
  end

  relationships do
    belongs_to :overridden_by_user, ReviewRelay.Accounts.User,
      source_attribute: :overridden_by_user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :review, ReviewRelay.Reviews.Review,
      source_attribute: :review_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :draft, ReviewRelay.Reviews.ReviewDraft,
      source_attribute: :draft_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
