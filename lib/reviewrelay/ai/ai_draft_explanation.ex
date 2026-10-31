defmodule ReviewRelay.AI.AIDraftExplanation do
  @moduledoc "Table `ai_draft_explanations` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.AI,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "ai_draft_explanations"
    repo ReviewRelay.Repo

    references do
      reference :review, on_delete: :delete, index?: false
      reference :draft, on_delete: :delete, index?: false
    end

    identity_index_names ai_draft_explanations_draft_id_unique: "ai_draft_explanations_draft_id_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    create :store do
      description "Stores (or replaces) the explanation facts of a draft."
      accept [:draft_id, :review_id, :facts_json]
      upsert? true
      upsert_identity :ai_draft_explanations_draft_id_unique
      upsert_fields [:facts_json, :created_at]
    end
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      forbid_unless ReviewRelay.Policies.Checks.TenantMember
      authorize_if ReviewRelay.AI.Checks.AccessibleReview
    end

    policy action_type([:create, :update, :destroy]) do
      forbid_if always()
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

    attribute :draft_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :review_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :facts_json, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
  end

  relationships do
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

  identities do
    identity :ai_draft_explanations_draft_id_unique, [:draft_id]
  end
end
