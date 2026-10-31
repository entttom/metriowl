defmodule ReviewRelay.Insights.KnowledgeEdge do
  @moduledoc "Table `knowledge_edges` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Insights,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "knowledge_edges"
    repo ReviewRelay.Repo

    references do
      reference :to_node, on_delete: :delete, index?: false
      reference :from_node, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :weight, "knowledge_edges_weight_check_0",
        check: "weight>=0 AND weight<=1",
        message: "is invalid"
    end

    custom_indexes do
      index ["to_node_id", "relation"], name: "knowledge_edges_to_idx"
      index ["from_node_id", "relation"], name: "knowledge_edges_from_idx"
    end

    identity_index_names knowledge_edges_unique: "knowledge_edges_unique"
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
      forbid_unless {ReviewRelay.Insights.Checks.AccessibleApp, path: [:from_node], global: true}
      authorize_if {ReviewRelay.Insights.Checks.AccessibleApp, path: [:to_node], global: true}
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

    attribute :from_node_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :to_node_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :relation, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :weight, :float, allow_nil?: false, default: 1.0, public?: true

    attribute :evidence_json, :string,
      allow_nil?: false,
      default: "{}",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :to_node, ReviewRelay.Insights.KnowledgeNode,
      source_attribute: :to_node_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :from_node, ReviewRelay.Insights.KnowledgeNode,
      source_attribute: :from_node_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :knowledge_edges_unique, [:from_node_id, :to_node_id, :relation]
  end
end
