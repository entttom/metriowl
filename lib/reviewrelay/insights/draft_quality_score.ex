defmodule ReviewRelay.Insights.DraftQualityScore do
  @moduledoc "Table `draft_quality_scores` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Insights,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "draft_quality_scores"
    repo ReviewRelay.Repo

    references do
      reference :draft, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :brand_voice_score, "draft_quality_scores_brand_voice_score_check_0",
        check: "brand_voice_score BETWEEN 0 AND 100",
        message: "is invalid"

      check_constraint :diversity_score, "draft_quality_scores_diversity_score_check_1",
        check: "diversity_score BETWEEN 0 AND 100",
        message: "is invalid"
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

    attribute :brand_voice_score, :integer, allow_nil?: false, default: 0, public?: true
    attribute :diversity_score, :integer, allow_nil?: false, default: 0, public?: true

    attribute :warnings_json, :string,
      allow_nil?: false,
      default: "[]",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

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
