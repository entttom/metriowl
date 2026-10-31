defmodule ReviewRelay.Accounts.User do
  @moduledoc "Table `users` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Accounts,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "users"
    repo ReviewRelay.Repo

    check_constraints do
      check_constraint :role, "users_role_check_0", check: "role IN('admin','editor','viewer')", message: "is invalid"
    end

    custom_indexes do
      index ["telegram_user_id"],
        name: "users_telegram_user_unique",
        unique: true,
        where: "telegram_user_id IS NOT NULL"
    end

    identity_index_names users_username_unique: "users_username_unique"
  end

  field_policies do
    # Security review finding 10: secret columns only for the system actor.
    field_policy [:password_hash, :totp_secret_encrypted, :recovery_codes_json] do
      authorize_if ReviewRelay.Policies.Checks.SystemActor
    end

    field_policy :* do
      authorize_if always()
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    update :update_account do
      description "Admin edit on the users page (display name, sign-in email, role, enabled, app scope, password reset)."
      accept [:display_name, :email, :role, :enabled, :access_all_apps, :password_hash]
    end

    update :set_telegram do
      description "Admin links/unlinks the Telegram user id."
      accept [:telegram_user_id]
    end

    update :update_security do
      description "Self-service password and two-factor changes of the signed-in user."
      accept [:password_hash, :totp_secret_encrypted, :totp_enabled, :recovery_codes_json, :mfa_updated_at]
      # The self-only policy is a filter check: evaluate it on the loaded record instead of inside the atomic UPDATE.
      require_atomic? false
    end

    update :record_login do
      description "Last sign-in timestamp (login flows run as the system actor)."
      accept [:last_login_at]
    end
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if ReviewRelay.Policies.Checks.TenantMember
    end

    policy action(:update_security) do
      forbid_unless ReviewRelay.Policies.Checks.TenantMember
      authorize_if expr(id == ^actor(:user_id))
    end

    policy action([:create, :update, :destroy, :update_account, :set_telegram]) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end

    policy action(:record_login) do
      forbid_if always()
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

    attribute :username, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :display_name, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :email, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :password_hash, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :role, :string,
      allow_nil?: false,
      default: "viewer",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :access_all_apps, :boolean, allow_nil?: false, default: false, public?: true

    attribute :telegram_user_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :enabled, :boolean, allow_nil?: false, default: true, public?: true
    attribute :last_login_at, :utc_datetime_usec, allow_nil?: true, public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true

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
  end

  identities do
    identity :users_username_unique, [:username]
  end
end
