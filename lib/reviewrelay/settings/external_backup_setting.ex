defmodule ReviewRelay.Settings.ExternalBackupSetting do
  @moduledoc "Table `external_backup_settings` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Settings,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "external_backup_settings"
    repo ReviewRelay.Repo

    check_constraints do
      check_constraint :id, "external_backup_settings_id_check_0", check: "id = 1", message: "is invalid"

      check_constraint :provider, "external_backup_settings_provider_check_1",
        check: "provider IN ('webdav','s3')",
        message: "is invalid"
    end
  end

  field_policies do
    # Security review finding 10: secret columns only for the system actor and tenant admins.
    field_policy [
      :username_encrypted,
      :password_encrypted,
      :access_key_encrypted,
      :secret_key_encrypted,
      :backup_passphrase_encrypted
    ] do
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
    attribute :enabled, :boolean, allow_nil?: false, default: false, public?: true

    attribute :provider, :string,
      allow_nil?: false,
      default: "webdav",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :endpoint, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :bucket, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :region, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :prefix, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :username_encrypted, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :password_encrypted, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :access_key_encrypted, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :secret_key_encrypted, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :backup_passphrase_encrypted, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :last_backup_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :last_restore_test_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :last_error, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :last_backup_name, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    update_timestamp :updated_at, writable?: true, public?: true
  end
end
