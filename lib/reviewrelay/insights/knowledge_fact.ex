defmodule ReviewRelay.Insights.KnowledgeFact do
  @moduledoc "Table `knowledge_facts` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Insights,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "knowledge_facts"
    repo ReviewRelay.Repo

    references do
      reference :app, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :source_type, "knowledge_facts_source_type_check_0",
        check: "source_type IN('manual','release_note','known_issue','github','support','review','derived','system')",
        message: "is invalid"

      check_constraint :confidence, "knowledge_facts_confidence_check_1",
        check: "confidence BETWEEN 0 AND 100",
        message: "is invalid"

      check_constraint :status, "knowledge_facts_status_check_2",
        check: "status IN('current','stale','rejected')",
        message: "is invalid"
    end

    custom_indexes do
      index ["app_id", "status", "expires_at", "confidence DESC"], name: "knowledge_facts_current_idx"
    end

    identity_index_names knowledge_facts_source_unique: "knowledge_facts_source_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    update :reject do
      description "A human marks the fact invalid; syncs with an unchanged value keep it rejected."
      accept []
      change set_attribute(:status, "rejected")
    end
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      forbid_unless ReviewRelay.Policies.Checks.TenantMember
      authorize_if {ReviewRelay.Insights.Checks.AccessibleApp, global: true}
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

    attribute :app_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :fact_key, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :value, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :source_type, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :source_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :confidence, :integer, allow_nil?: false, default: 50, public?: true

    attribute :status, :string,
      allow_nil?: false,
      default: "current",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :verified_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :expires_at, :utc_datetime_usec, allow_nil?: true, public?: true
    create_timestamp :created_at, writable?: true, public?: true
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
    identity :knowledge_facts_source_unique, [:app_id, :fact_key, :source_type, :source_id]
  end
end
