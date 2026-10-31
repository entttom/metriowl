defmodule ReviewRelay.Notifications.WebPushSetting do
  @moduledoc "Table `web_push_settings` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Notifications,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "web_push_settings"
    repo ReviewRelay.Repo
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

    create :save do
      description "Creates the Web Push settings row with new VAPID keys (admin)."
      accept [:id, :enabled, :subject, :public_key, :private_key_encrypted]
    end

    update :edit do
      description "Replaces the VAPID keys or toggles Web Push (admin)."
      accept [:enabled, :subject, :public_key, :private_key_encrypted]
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

    attribute :subject, :string,
      allow_nil?: false,
      default: "mailto:admin@example.com",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :public_key, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :private_key_encrypted, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    update_timestamp :updated_at, writable?: true, public?: true
  end
end
