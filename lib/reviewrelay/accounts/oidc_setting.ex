defmodule ReviewRelay.Accounts.OidcSetting do
  @moduledoc "Table `oidc_settings` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Accounts,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "oidc_settings"
    repo ReviewRelay.Repo

    check_constraints do
      check_constraint :id, "oidc_settings_id_check_0", check: "id=1", message: "is invalid"

      check_constraint :default_role, "oidc_settings_default_role_check_3",
        check: "default_role IN('admin','editor','viewer')",
        message: "is invalid"
    end
  end

  field_policies do
    # Security review finding 10: secret columns only for the system actor and tenant admins.
    field_policy [:client_secret_encrypted] do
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

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end

    policy action_type([:create, :update]) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end

    policy action_type(:destroy) do
      forbid_if always()
    end
  end

  multitenancy do
    strategy :context
  end

  attributes do
    attribute :id, :integer, primary_key?: true, allow_nil?: false, default: 1, public?: true
    attribute :enabled, :boolean, allow_nil?: false, default: false, public?: true
    attribute :issuer, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :client_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :client_secret_encrypted, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :scopes, :string,
      allow_nil?: false,
      default: "openid profile email",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :allowed_domains, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :auto_provision, :boolean, allow_nil?: false, default: false, public?: true

    attribute :default_role, :string,
      allow_nil?: false,
      default: "viewer",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    update_timestamp :updated_at, writable?: true, public?: true
  end
end
