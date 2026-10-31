defmodule ReviewRelay.Control.ServerAdmin do
  @moduledoc "Table `server_admins` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Control,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "server_admins"
    repo ReviewRelay.Repo

    identity_index_names server_admins_email_unique: "server_admins_email_unique",
                         server_admins_username_unique: "server_admins_username_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    update :update_security do
      description "Self-service password and two-factor changes of the signed-in server administrator."
      accept [:password_hash, :totp_secret_encrypted, :totp_enabled, :recovery_codes_json, :mfa_updated_at]
      # The self-only policy is a filter check: evaluate it on the loaded record instead of inside the atomic UPDATE.
      require_atomic? false
    end

    update :record_login do
      accept [:last_login_at]
    end
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if expr(id == ^actor(:server_admin_id))
    end

    policy action(:update_security) do
      authorize_if expr(id == ^actor(:server_admin_id))
    end

    policy action_type([:create, :destroy]) do
      forbid_if always()
    end

    policy action([:update, :record_login]) do
      forbid_if always()
    end
  end

  attributes do
    attribute :id, :string,
      primary_key?: true,
      allow_nil?: false,
      default: &Ash.UUID.generate/0,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :username, :ci_string, allow_nil?: false, public?: true
    attribute :display_name, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :email, :ci_string, allow_nil?: false, public?: true

    attribute :password_hash, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :enabled, :boolean, allow_nil?: false, default: true, public?: true

    attribute :totp_secret_encrypted, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :totp_enabled, :boolean, allow_nil?: false, default: false, public?: true

    attribute :recovery_codes_json, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :mfa_updated_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :last_login_at, :utc_datetime_usec, allow_nil?: true, public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  identities do
    identity :server_admins_email_unique, [:email]
    identity :server_admins_username_unique, [:username]
  end
end
