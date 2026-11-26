defmodule MetriOwl.AI.ReviewLabel do
  @moduledoc "Table `review_labels` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.AI,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "review_labels"
    repo MetriOwl.Repo

    identity_index_names review_labels_slug_unique: "review_labels_slug_unique"
  end

  code_interface do
    define :create_label, action: :create
    define :update_label, action: :update
  end

  actions do
    defaults [:read, :destroy]

    create :create do
      description "Creates a label (`/api/labels/create`): name required, slug `[a-z0-9-]{2,64}`, unique."
      primary? true
      accept [:name, :slug, :description]
      change MetriOwl.AI.ReviewLabel.Normalize
      validate MetriOwl.AI.ReviewLabel.Validate
      change {MetriOwl.AI.ReviewLabel.Audit, event: "label.created"}
    end

    update :update do
      description "Updates name, description and enabled (`/api/labels/update`); the slug never changes."
      primary? true
      require_atomic? false
      accept [:name, :description, :enabled]
      change MetriOwl.AI.ReviewLabel.Normalize
      validate MetriOwl.AI.ReviewLabel.Validate
      change {MetriOwl.AI.ReviewLabel.Audit, event: "label.updated"}
    end
  end

  policies do
    bypass MetriOwl.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      access_type :strict
      authorize_if MetriOwl.Policies.Checks.TenantMember
    end

    policy action_type([:create, :update, :destroy]) do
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

    attribute :name, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :slug, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :description, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :enabled, :boolean, allow_nil?: false, default: true, public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  identities do
    identity :review_labels_slug_unique, [:slug]
  end
end
