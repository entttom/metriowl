defmodule ReviewRelay.Settings.ServiceStatusIntegration do
  @moduledoc "Table `service_status_integrations` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Settings,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "service_status_integrations"
    repo ReviewRelay.Repo

    references do
      reference :app, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :provider, "service_status_integrations_provider_check_0",
        check: "provider IN ('generic','statuspage','apple','google')",
        message: "is invalid"
    end
  end

  field_policies do
    # Security review finding 10: secret columns only for the system actor and tenant admins.
    field_policy [:auth_encrypted] do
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

  # Real rules (Settings area): members read, admins change.
  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if ReviewRelay.Policies.Checks.TenantMember
    end

    # Security review finding 10: users with restricted app access only see rows of their apps (or global rows).
    policy action_type(:read) do
      authorize_if {ReviewRelay.Policies.Checks.AccessibleApp, attribute: :app_id, allow_nil: true}
    end

    policy action_type([:create, :update, :destroy]) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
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

    attribute :app_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :name, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :provider, :string,
      allow_nil?: false,
      default: "generic",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :url, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :auth_encrypted, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :enabled, :boolean, allow_nil?: false, default: true, public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :app, ReviewRelay.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
