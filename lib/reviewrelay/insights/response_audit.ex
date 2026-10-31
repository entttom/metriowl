defmodule ReviewRelay.Insights.ResponseAudit do
  @moduledoc "Table `response_audits` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Insights,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "response_audits"
    repo ReviewRelay.Repo

    references do
      reference :review, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :contradiction_score, "response_audits_contradiction_score_check_0",
        check: "contradiction_score BETWEEN 0 AND 100",
        message: "is invalid"

      check_constraint :stale_score, "response_audits_stale_score_check_1",
        check: "stale_score BETWEEN 0 AND 100",
        message: "is invalid"
    end

    custom_indexes do
      index ["contradiction_score DESC", "stale_score DESC", "checked_at DESC"], name: "response_audits_risk_idx"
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

    attribute :contradiction_score, :integer, allow_nil?: false, default: 0, public?: true
    attribute :stale_score, :integer, allow_nil?: false, default: 0, public?: true

    attribute :issues_json, :string,
      allow_nil?: false,
      default: "[]",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :checked_at, :utc_datetime_usec, allow_nil?: false, public?: true
  end

  relationships do
    belongs_to :review, ReviewRelay.Reviews.Review,
      source_attribute: :review_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
