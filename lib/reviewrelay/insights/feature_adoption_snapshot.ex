defmodule ReviewRelay.Insights.FeatureAdoptionSnapshot do
  @moduledoc "Table `feature_adoption_snapshots` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Insights,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "feature_adoption_snapshots"
    repo ReviewRelay.Repo

    references do
      reference :app, on_delete: :delete, index?: false
      reference :feature_request, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :before_mentions, "feature_adoption_snapshots_before_mentions_check_0",
        check: "before_mentions>=0",
        message: "is invalid"

      check_constraint :after_mentions, "feature_adoption_snapshots_after_mentions_check_1",
        check: "after_mentions>=0",
        message: "is invalid"
    end

    identity_index_names feature_adoption_unique: "feature_adoption_unique"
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
      authorize_if {ReviewRelay.Insights.Checks.AccessibleApp, []}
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

    attribute :app_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :version, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :before_mentions, :integer, allow_nil?: false, default: 0, public?: true
    attribute :after_mentions, :integer, allow_nil?: false, default: 0, public?: true
    attribute :before_rating, :float, allow_nil?: true, public?: true
    attribute :after_rating, :float, allow_nil?: true, public?: true
    attribute :sentiment_score, :float, allow_nil?: true, public?: true

    attribute :body_json, :string,
      allow_nil?: false,
      default: "{}",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :generated_at, :utc_datetime_usec, allow_nil?: false, public?: true
  end

  relationships do
    belongs_to :app, ReviewRelay.Reviews.App,
      source_attribute: :app_id,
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
    identity :feature_adoption_unique, [:feature_request_id, :version]
  end
end
