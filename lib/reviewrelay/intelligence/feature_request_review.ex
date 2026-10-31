defmodule ReviewRelay.Intelligence.FeatureRequestReview do
  @moduledoc "Table `feature_request_reviews` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Intelligence,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "feature_request_reviews"
    repo ReviewRelay.Repo

    references do
      reference :review, on_delete: :delete, index?: false
      reference :feature_request, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["review_id", "feature_request_id"], name: "feature_request_reviews_review_idx"
    end

    identity_index_names feature_request_reviews_unique: "feature_request_reviews_unique"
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
      authorize_if {ReviewRelay.Intelligence.Checks.AppAccess, path: [:feature_request]}
    end

    policy action_type([:create, :update, :destroy]) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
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

    attribute :feature_request_id, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :review_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :review, ReviewRelay.Reviews.Review,
      source_attribute: :review_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :feature_request, ReviewRelay.Intelligence.FeatureRequest,
      source_attribute: :feature_request_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :feature_request_reviews_unique, [:feature_request_id, :review_id]
  end
end
