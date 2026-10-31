defmodule ReviewRelay.Intelligence.ReviewTriageState do
  @moduledoc "Table `review_triage_state` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Intelligence,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "review_triage_state"
    repo ReviewRelay.Repo

    references do
      reference :rule, on_delete: :nilify, index?: false
      reference :review, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :priority, "review_triage_state_priority_check_0",
        check: "priority IN('low','normal','high','urgent')",
        message: "is invalid"

      check_constraint :route, "review_triage_state_route_check_1",
        check: "route IN('general','support','development')",
        message: "is invalid"
    end

    custom_indexes do
      index ["priority", "route", "review_id"], name: "review_triage_state_priority_idx"
      index ["route", "priority", "updated_at"], name: "review_triage_state_route_idx"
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
      authorize_if {ReviewRelay.Intelligence.Checks.AppAccess, path: [:review]}
    end

    policy action_type([:create, :update, :destroy]) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
      forbid_unless ReviewRelay.Policies.Checks.TenantEditor
      authorize_if {ReviewRelay.Intelligence.Checks.ChangesetApp, review: :review_id}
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

    attribute :rule_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :priority, :string,
      allow_nil?: false,
      default: "normal",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :route, :string,
      allow_nil?: false,
      default: "general",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :applied_at, :utc_datetime_usec, allow_nil?: false, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :rule, ReviewRelay.Intelligence.TriageRule,
      source_attribute: :rule_id,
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
