defmodule MetriOwl.ProductAnalytics.Session do
  @moduledoc """
  Table `pa_sessions`: one row per SDK session (`sessionId`, scoped to the app). A session is **not** an
  installation: the SDKs create a new session id after one hour of inactivity and on every app launch (Kotlin) or
  client restart (Swift). The row links the session to an installation id once any event of the session carries one,
  so events sent without the id are attributed too. Pruned together with the raw events.
  """
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.ProductAnalytics,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "pa_sessions"
    repo MetriOwl.Repo

    migration_defaults id: "fragment(\"gen_random_uuid()::text\")"

    references do
      reference :app, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["app_id", "started_at"], name: "pa_sessions_app_started_idx"
      index ["last_event_at"], name: "pa_sessions_last_event_idx"
    end

    identity_index_names pa_sessions_unique: "pa_sessions_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass MetriOwl.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      forbid_unless MetriOwl.Policies.Checks.TenantMember
      authorize_if {MetriOwl.Policies.Checks.AccessibleApp, attribute: :app_id}
    end

    # Written only by ingestion and the maintenance job (system actor); admins erase data through
    # `MetriOwl.ProductAnalytics.Privacy`, which checks the role and then runs as the system actor.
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

    attribute :app_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :session_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :installation_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :platform, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :app_version, :string,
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

    attribute :device_model, :string,
      allow_nil?: false,
      default: "",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :country_code, :string,
      allow_nil?: false,
      default: "",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :region_name, :string,
      allow_nil?: false,
      default: "",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :engine_name, :string,
      allow_nil?: false,
      default: "",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :user_hash, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :is_debug, :boolean, allow_nil?: false, default: false, public?: true
    attribute :started_at, :utc_datetime_usec, allow_nil?: false, public?: true
    attribute :last_event_at, :utc_datetime_usec, allow_nil?: false, public?: true
    attribute :event_count, :integer, allow_nil?: false, default: 0, public?: true
  end

  relationships do
    belongs_to :app, MetriOwl.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :pa_sessions_unique, [:app_id, :session_id]
  end
end
