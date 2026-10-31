defmodule ReviewRelay.Insights.ReviewInsight do
  @moduledoc "Table `review_insights` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Insights,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "review_insights"
    repo ReviewRelay.Repo

    references do
      reference :review, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :churn_risk, "review_insights_churn_risk_check_0",
        check: "churn_risk BETWEEN 0 AND 100",
        message: "is invalid"

      check_constraint :severity_score, "review_insights_severity_score_check_2",
        check: "severity_score BETWEEN 0 AND 100",
        message: "is invalid"

      check_constraint :resolution_score, "review_insights_resolution_score_check_3",
        check: "resolution_score BETWEEN 0 AND 100",
        message: "is invalid"
    end

    custom_indexes do
      index ["ABS(COALESCE(sentiment_shift,0))"], name: "review_insights_shift_idx"
      index ["duplicate_group_key", "updated_at DESC"], name: "review_insights_duplicate_idx"
      index ["severity_score DESC", "churn_risk DESC", "updated_at DESC"], name: "review_insights_severity_idx"
      index ["reviewer_key", "updated_at DESC"], name: "review_insights_reviewer_idx"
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
      authorize_if {ReviewRelay.Insights.Checks.AccessibleApp, path: [:review]}
    end

    policy action_type([:create, :update, :destroy]) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end
  end

  multitenancy do
    strategy :context
  end

  attributes do
    attribute :review_id, :string,
      primary_key?: true,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :reviewer_key, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :churn_risk, :integer, allow_nil?: false, default: 0, public?: true

    attribute :expectation_gap_json, :string,
      allow_nil?: false,
      default: "[]",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :metadata_feedback_json, :string,
      allow_nil?: false,
      default: "[]",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :billing_sensitive, :boolean, allow_nil?: false, default: false, public?: true
    attribute :sentiment_score, :float, allow_nil?: true, public?: true
    attribute :sentiment_shift, :float, allow_nil?: true, public?: true

    attribute :duplicate_group_key, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :severity_score, :integer, allow_nil?: false, default: 0, public?: true
    attribute :resolution_score, :integer, allow_nil?: false, default: 0, public?: true

    attribute :resolution_reason, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :detected_at, :utc_datetime_usec, allow_nil?: false, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :review, ReviewRelay.Reviews.Review,
      source_attribute: :review_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
