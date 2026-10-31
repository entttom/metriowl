defmodule ReviewRelay.Intelligence.ProductDecision do
  @moduledoc "Table `product_decisions` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Intelligence,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "product_decisions"
    repo ReviewRelay.Repo

    references do
      reference :user, on_delete: :nilify, index?: false
    end

    check_constraints do
      check_constraint :entity_type, "product_decisions_entity_type_check_0",
        check: "entity_type IN('review','feature_request','incident','known_issue','feedback_item')",
        message: "is invalid"

      check_constraint :decision, "product_decisions_decision_check_1",
        check: "decision IN('accepted','rejected','wont_fix','needs_investigation','planned')",
        message: "is invalid"
    end

    custom_indexes do
      index ["entity_type", "entity_id", "updated_at DESC"], name: "product_decisions_entity_idx"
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
      authorize_if ReviewRelay.Policies.Checks.TenantMember
    end

    policy action_type(:create) do
      authorize_if ReviewRelay.Policies.Checks.TenantEditor
    end

    policy action_type([:update, :destroy]) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end

    # Security review finding 10: rows created by a user are attributed to that user only.
    policy action_type(:create) do
      authorize_if {ReviewRelay.Policies.Checks.OwnRowOnCreate, attribute: :user_id}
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

    attribute :entity_type, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :entity_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :decision, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :rationale, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :user_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :user, ReviewRelay.Accounts.User,
      source_attribute: :user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
