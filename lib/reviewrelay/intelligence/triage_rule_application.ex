defmodule ReviewRelay.Intelligence.TriageRuleApplication do
  @moduledoc "Table `triage_rule_applications` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Intelligence,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "triage_rule_applications"
    repo ReviewRelay.Repo

    references do
      reference :review, on_delete: :delete, index?: false
      reference :rule, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["review_id", "applied_at DESC"], name: "triage_rule_applications_review_idx"
    end

    identity_index_names triage_rule_applications_unique: "triage_rule_applications_unique"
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
      authorize_if {ReviewRelay.Intelligence.Checks.AppAccess, path: [:review]}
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

    attribute :rule_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :review_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :result_json, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :applied_at, :utc_datetime_usec, allow_nil?: false, public?: true
  end

  relationships do
    belongs_to :review, ReviewRelay.Reviews.Review,
      source_attribute: :review_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :rule, ReviewRelay.Intelligence.TriageRule,
      source_attribute: :rule_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :triage_rule_applications_unique, [:rule_id, :review_id]
  end
end
