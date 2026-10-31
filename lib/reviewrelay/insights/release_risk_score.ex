defmodule ReviewRelay.Insights.ReleaseRiskScore do
  @moduledoc "Table `release_risk_scores` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Insights,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "release_risk_scores"
    repo ReviewRelay.Repo

    references do
      reference :app, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :risk_score, "release_risk_scores_risk_score_check_0",
        check: "risk_score BETWEEN 0 AND 100",
        message: "is invalid"
    end

    custom_indexes do
      index ["risk_score DESC", "updated_at DESC"], name: "release_risk_score_idx"
    end

    identity_index_names release_risk_unique: "release_risk_unique"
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

    attribute :app_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :version, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :platform, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :risk_score, :integer, allow_nil?: false, default: 0, public?: true

    attribute :components_json, :string,
      allow_nil?: false,
      default: "{}",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :app, ReviewRelay.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :release_risk_unique, [:app_id, :version, :platform]
  end
end
