defmodule ReviewRelay.Control.Tenant do
  @moduledoc "Table `tenants` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Control,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "tenants"
    repo ReviewRelay.Repo

    identity_index_names tenants_slug_unique: "tenants_slug_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy always() do
      authorize_if ReviewRelay.Policies.Checks.ServerAdmin
    end
  end

  attributes do
    attribute :id, :string,
      primary_key?: true,
      allow_nil?: false,
      default: &Ash.UUID.generate/0,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :slug, :ci_string, allow_nil?: false, public?: true
    attribute :name, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :enabled, :boolean, allow_nil?: false, default: true, public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  identities do
    identity :tenants_slug_unique, [:slug]
  end
end
