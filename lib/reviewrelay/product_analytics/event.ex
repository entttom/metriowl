defmodule ReviewRelay.ProductAnalytics.Event do
  @moduledoc """
  Table `pa_events`: raw usage events as received from the Aptabase SDKs (one row per event).

  * `event_at` is the client timestamp (UTC, second precision from both SDKs), `day` its UTC date, `received_at`
    the server time. `installation_id` is the optional pseudonymous installation id sent in `props.installation_id`
    (or inherited from another event of the same session); it is removed from `props`.
  * No IP address, no User-Agent, no geo data is stored. `props` holds at most 50 primitive values.
  * Deleted after `pa_settings.raw_retention_days` by `ReviewRelay.ProductAnalytics.Maintenance`; daily aggregates
    without installation ids are kept in the rollup tables.
  * There is no event id in the Aptabase protocol, so events are not deduplicated (see `docs/PRODUCT_ANALYTICS.md`).

  Written in bulk with parameterised SQL by `ReviewRelay.ProductAnalytics.Ingest` (system context after the key check);
  the resource exists for reads, policies and migrations.
  """
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.ProductAnalytics,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "pa_events"
    repo ReviewRelay.Repo

    migration_defaults props: "fragment(\"'{}'::jsonb\")"

    references do
      reference :app, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["app_id", "day"], name: "pa_events_app_day_idx"
      index ["app_id", "event_name", "day"], name: "pa_events_app_name_day_idx"
      index ["app_id", "session_id"], name: "pa_events_app_session_idx"

      index ["app_id", "installation_id", "day"],
        name: "pa_events_app_installation_idx",
        where: "installation_id IS NOT NULL"

      index ["day"], name: "pa_events_day_idx"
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

    # Written only by ingestion and the maintenance job (system actor); admins erase data through
    # `ReviewRelay.ProductAnalytics.Privacy`, which checks the role and then runs as the system actor.
    policy action_type([:create, :update, :destroy]) do
      forbid_if always()
    end
  end

  multitenancy do
    strategy :context
  end

  attributes do
    integer_primary_key :id, public?: true

    attribute :app_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :key_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :platform, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :event_name, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :event_at, :utc_datetime_usec, allow_nil?: false, public?: true
    attribute :day, :date, allow_nil?: false, public?: true
    attribute :received_at, :utc_datetime_usec, allow_nil?: false, public?: true
    attribute :session_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :installation_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :is_debug, :boolean, allow_nil?: false, default: false, public?: true

    attribute :app_version, :string,
      allow_nil?: false,
      default: "",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :app_build, :string,
      allow_nil?: false,
      default: "",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :os_name, :string,
      allow_nil?: false,
      default: "",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :os_version, :string,
      allow_nil?: false,
      default: "",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :locale, :string,
      allow_nil?: false,
      default: "",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :device_model, :string,
      allow_nil?: false,
      default: "",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :sdk_version, :string,
      allow_nil?: false,
      default: "",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :props, :map, allow_nil?: false, default: %{}, public?: true
  end

  relationships do
    belongs_to :app, ReviewRelay.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
