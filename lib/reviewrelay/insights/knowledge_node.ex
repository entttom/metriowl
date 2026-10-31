defmodule ReviewRelay.Insights.KnowledgeNode do
  @moduledoc "Table `knowledge_nodes` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Insights,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "knowledge_nodes"
    repo ReviewRelay.Repo

    references do
      reference :app, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :node_type, "knowledge_nodes_node_type_check_0",
        check:
          "node_type IN('app','review','incident','known_issue','feature_request','release','feedback_item','support_ticket','decision','evidence_pack','fact')",
        message: "is invalid"
    end

    custom_indexes do
      index ["app_id", "node_type", "updated_at DESC"], name: "knowledge_nodes_app_idx"
    end

    identity_index_names knowledge_nodes_entity_unique: "knowledge_nodes_entity_unique"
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

    attribute :node_type, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :entity_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :app_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :label, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :summary, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :metadata_json, :string,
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
    identity :knowledge_nodes_entity_unique, [:node_type, :entity_id]
  end
end
