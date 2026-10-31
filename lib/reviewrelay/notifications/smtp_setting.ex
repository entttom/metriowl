defmodule ReviewRelay.Notifications.SmtpSetting do
  @moduledoc "Table `smtp_settings` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Notifications,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "smtp_settings"
    repo ReviewRelay.Repo

    check_constraints do
      check_constraint :port, "smtp_settings_port_check_0", check: "port BETWEEN 1 AND 65535", message: "is invalid"
    end
  end

  field_policies do
    # Security review finding 10: secret columns only for the system actor and tenant admins.
    field_policy [:password_encrypted] do
      authorize_if ReviewRelay.Policies.Checks.SystemActor
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end

    field_policy :* do
      authorize_if always()
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    create :save do
      description "Creates the SMTP settings row (admin)."

      accept [
        :id,
        :enabled,
        :host,
        :port,
        :secure,
        :username,
        :password_encrypted,
        :from_name,
        :from_email,
        :base_url
      ]
    end

    update :edit do
      description "Updates the SMTP settings (admin)."
      accept [:enabled, :host, :port, :secure, :username, :password_encrypted, :from_name, :from_email, :base_url]
    end
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end

    policy action([:save, :edit]) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end
  end

  multitenancy do
    strategy :context
  end

  attributes do
    attribute :id, :integer, primary_key?: true, allow_nil?: false, default: 1, public?: true
    attribute :enabled, :boolean, allow_nil?: false, default: false, public?: true
    attribute :host, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :port, :integer, allow_nil?: false, default: 587, public?: true
    attribute :secure, :boolean, allow_nil?: false, default: false, public?: true
    attribute :username, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :password_encrypted, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :from_name, :string,
      allow_nil?: false,
      default: "ReviewRelay",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :from_email, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :base_url, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end
end
