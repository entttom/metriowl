defmodule ReviewRelay.Intelligence.CompetitorReview do
  @moduledoc "Table `competitor_reviews` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Intelligence,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "competitor_reviews"
    repo ReviewRelay.Repo

    references do
      reference :competitor, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :rating, "competitor_reviews_rating_check_0",
        check: "rating BETWEEN 1 AND 5",
        message: "is invalid"
    end

    custom_indexes do
      index ["competitor_id", "source_created_at DESC"], name: "competitor_reviews_recent_idx"
    end

    identity_index_names competitor_reviews_unique: "competitor_reviews_unique"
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
      authorize_if ReviewRelay.Intelligence.Checks.AllApps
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

    attribute :competitor_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :external_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :rating, :integer, allow_nil?: false, public?: true
    attribute :title, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :body, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :reviewer, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :territory, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :source_created_at, :utc_datetime_usec, allow_nil?: true, public?: true
    create_timestamp :created_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :competitor, ReviewRelay.Intelligence.CompetitorApp,
      source_attribute: :competitor_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :competitor_reviews_unique, [:competitor_id, :external_id]
  end
end
