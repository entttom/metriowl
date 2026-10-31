defmodule ReviewRelay.Public.TelemetrySignal do
  @moduledoc "Table `telemetry_signals` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Public,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "telemetry_signals"
    repo ReviewRelay.Repo

    references do
      reference :app, on_delete: :delete, index?: false
      reference :integration, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["app_id", "app_version", "last_seen_at DESC"], name: "telemetry_signals_app_version_idx"

      index ["integration_id", "external_id"],
        name: "telemetry_signals_external_unique",
        unique: true,
        where: "external_id IS NOT NULL"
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
      forbid_unless ReviewRelay.Policies.Checks.TenantMember
      authorize_if {ReviewRelay.Policies.Checks.AccessibleApp, attribute: :app_id}
    end

    # Written only by the public endpoints, the worker and the ingest/sync code (system actor).
    policy action_type([:create, :update, :destroy]) do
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

    attribute :integration_id, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :app_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :external_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :kind, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :title, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :fingerprint, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :app_version, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :severity, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :event_count, :integer, allow_nil?: false, default: 0, public?: true
    attribute :affected_users, :integer, allow_nil?: true, public?: true
    attribute :first_seen_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :last_seen_at, :utc_datetime_usec, allow_nil?: false, public?: true
    attribute :raw_url, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :app, ReviewRelay.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :integration, ReviewRelay.Public.TelemetryIntegration,
      source_attribute: :integration_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
