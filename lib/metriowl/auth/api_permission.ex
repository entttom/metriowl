defmodule MetriOwl.Auth.ApiPermission do
  @moduledoc """
  Table `api_permissions`: the deviations of a tenant's API permission matrix from the catalog default
  (`MetriOwl.Auth.Permissions`). One row per changed cell (permission × role). Members of the tenant read it (to see
  their effective permissions), only tenant admins write it; `MetriOwl.Auth.Permissions.set_matrix/4` adds the
  step-up.
  """
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Accounts,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "api_permissions"
    repo MetriOwl.Repo

    migration_defaults id: "fragment(\"gen_random_uuid()::text\")"

    identity_index_names api_permissions_unique: "api_permissions_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass MetriOwl.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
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

    attribute :permission, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :role, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :allowed, :boolean, allow_nil?: false, default: false, public?: true
    attribute :updated_by, :string, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  identities do
    identity :api_permissions_unique, [:permission, :role]
  end
end
