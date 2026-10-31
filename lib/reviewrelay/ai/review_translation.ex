defmodule ReviewRelay.AI.ReviewTranslation do
  @moduledoc "Table `review_translations` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.AI,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "review_translations"
    repo ReviewRelay.Repo

    references do
      reference :draft, on_delete: :delete, index?: false
      reference :review, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :kind, "review_translations_kind_check_0",
        check: "kind IN('review_translation','draft_backtranslation')",
        message: "is invalid"
    end

    custom_indexes do
      index ["review_id", "kind", "created_at DESC"], name: "review_translations_review_idx"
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

    attribute :review_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :draft_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :kind, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :target_language, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :body, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :model, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
  end

  relationships do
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
