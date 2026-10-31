defmodule ReviewRelay.Insights.DraftIntelligence do
  @moduledoc "Table `draft_intelligence` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Insights,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "draft_intelligence"
    repo ReviewRelay.Repo

    references do
      reference :draft, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :ai_confidence, "draft_intelligence_ai_confidence_check_0",
        check: "ai_confidence BETWEEN 0 AND 100",
        message: "is invalid"

      check_constraint :fact_coverage, "draft_intelligence_fact_coverage_check_1",
        check: "fact_coverage BETWEEN 0 AND 100",
        message: "is invalid"

      check_constraint :human_effort_score, "draft_intelligence_human_effort_score_check_2",
        check: "human_effort_score BETWEEN 0 AND 100",
        message: "is invalid"

      check_constraint :edit_distance_ratio, "draft_intelligence_edit_distance_ratio_check_3",
        check: "edit_distance_ratio BETWEEN 0 AND 1",
        message: "is invalid"

      check_constraint :prompt_quality_score, "draft_intelligence_prompt_quality_score_check_4",
        check: "prompt_quality_score BETWEEN 0 AND 100",
        message: "is invalid"
    end

    custom_indexes do
      index ["prompt_quality_score", "ai_confidence", "updated_at DESC"], name: "draft_intelligence_quality_idx"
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
      authorize_if {ReviewRelay.Insights.Checks.AccessibleApp, path: [:draft, :review]}
    end

    policy action_type([:create, :update, :destroy]) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end
  end

  multitenancy do
    strategy :context
  end

  attributes do
    attribute :draft_id, :string,
      primary_key?: true,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :ai_confidence, :integer, allow_nil?: false, default: 0, public?: true
    attribute :fact_coverage, :integer, allow_nil?: false, default: 0, public?: true
    attribute :human_effort_score, :integer, allow_nil?: false, default: 0, public?: true
    attribute :edit_distance_ratio, :float, allow_nil?: false, default: 0.0, public?: true
    attribute :prompt_quality_score, :integer, allow_nil?: false, default: 0, public?: true

    attribute :detail_json, :string,
      allow_nil?: false,
      default: "{}",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :draft, ReviewRelay.Reviews.ReviewDraft,
      source_attribute: :draft_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
