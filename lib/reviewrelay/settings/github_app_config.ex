defmodule ReviewRelay.Settings.GithubAppConfig do
  @moduledoc "Table `github_app_config` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Settings,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "github_app_config"
    repo ReviewRelay.Repo

    check_constraints do
      check_constraint :id, "github_app_config_id_check_0", check: "id=1", message: "is invalid"
    end
  end

  field_policies do
    # Security review finding 10: secret columns only for the system actor and tenant admins.
    field_policy [:private_key_encrypted] do
      authorize_if ReviewRelay.Policies.Checks.SystemActor
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end

    field_policy :* do
      authorize_if always()
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  # Real rules (Settings area): contains secrets or server-side state; tenant admins only.
  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy always() do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end
  end

  multitenancy do
    strategy :context
  end

  attributes do
    attribute :id, :integer, primary_key?: true, allow_nil?: false, default: 1, public?: true
    attribute :app_id, :integer, allow_nil?: false, public?: true
    attribute :client_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :slug, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :name, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :owner_login, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :private_key_encrypted, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end
end
