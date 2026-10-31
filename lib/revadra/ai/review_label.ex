defmodule Revadra.AI.ReviewLabel do
  @moduledoc "Table `review_labels` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :revadra,
    domain: Revadra.AI,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "review_labels"
    repo Revadra.Repo

    identity_index_names review_labels_slug_unique: "review_labels_slug_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass Revadra.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if Revadra.Policies.Checks.TenantMember
    end

    policy action_type([:create, :update, :destroy]) do
      authorize_if Revadra.Policies.Checks.TenantAdmin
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
