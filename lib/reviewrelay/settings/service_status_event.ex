defmodule ReviewRelay.Settings.ServiceStatusEvent do
  @moduledoc "Table `service_status_events` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Settings,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "service_status_events"
    repo ReviewRelay.Repo

    references do
      reference :integration, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["integration_id", "external_id"],
        name: "service_status_event_unique",
        unique: true,
        where: "external_id IS NOT NULL"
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

    attribute :integration_id, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :external_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :state, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :title, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :detail, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :started_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :resolved_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :source_url, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :integration, ReviewRelay.Settings.ServiceStatusIntegration,
      source_attribute: :integration_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
