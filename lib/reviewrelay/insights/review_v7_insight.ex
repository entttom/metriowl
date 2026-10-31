defmodule ReviewRelay.Insights.ReviewV7Insight do
  @moduledoc "Table `review_v7_insights` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Insights,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "review_v7_insights"
    repo ReviewRelay.Repo

    references do
      reference :review, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :funnel_stage, "review_v7_insights_funnel_stage_check_0",
        check:
          "funnel_stage IS NULL OR funnel_stage IN('install','onboarding','registration','purchase','core_use','sync','export','support','cancellation','unknown')",
        message: "is invalid"

      check_constraint :baseline_anomaly_score, "review_v7_insights_baseline_anomaly_score_check_2",
        check: "baseline_anomaly_score BETWEEN 0 AND 100",
        message: "is invalid"

      check_constraint :country_anomaly_score, "review_v7_insights_country_anomaly_score_check_3",
        check: "country_anomaly_score BETWEEN 0 AND 100",
        message: "is invalid"
    end

    custom_indexes do
      index ["baseline_anomaly_score DESC", "country_anomaly_score DESC"], name: "review_v7_anomaly_idx"
      index ["question_detected", "review_id"], name: "review_v7_questions_idx"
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

    attribute :inferred_platform, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :devices_json, :string,
      allow_nil?: false,
      default: "[]",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :funnel_stage, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :question_detected, :boolean, allow_nil?: false, default: false, public?: true
    attribute :question_text, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :baseline_anomaly_score, :integer, allow_nil?: false, default: 0, public?: true
    attribute :country_anomaly_score, :integer, allow_nil?: false, default: 0, public?: true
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
