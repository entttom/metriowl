defmodule MetriOwl.Intelligence.FeedbackLink do
  @moduledoc "Table `feedback_links` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Intelligence,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "feedback_links"
    repo MetriOwl.Repo

    references do
      reference :feedback_item, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :entity_type, "feedback_links_entity_type_check_0",
        check: "entity_type IN('feature_request','incident','known_issue','review')",
        message: "is invalid"
    end

    identity_index_names feedback_links_unique: "feedback_links_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass MetriOwl.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      forbid_unless MetriOwl.Policies.Checks.TenantMember
      authorize_if {MetriOwl.Intelligence.Checks.AppAccess, path: [:feedback_item], allow_nil: false}
    end

    policy action_type(:create) do
      authorize_if MetriOwl.Policies.Checks.TenantEditor
    end

    policy action_type([:update, :destroy]) do
      authorize_if MetriOwl.Policies.Checks.TenantAdmin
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

    attribute :feedback_item_id, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :entity_type, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :entity_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :feedback_item, MetriOwl.Intelligence.FeedbackItem,
      source_attribute: :feedback_item_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :feedback_links_unique, [:feedback_item_id, :entity_type, :entity_id]
  end
end
