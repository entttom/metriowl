defmodule MetriOwl.ProductAnalytics.Error do
  @moduledoc """
  Table `pa_errors`: error reports received at `POST /api/v0/error` (Aptabase SDKs, e.g. Swift `trackError`, .NET
  MAUI), one row per report. Written by `MetriOwl.ProductAnalytics.ErrorReports` after the key check (system work);
  read by members with access to the app (`MetriOwl.ProductAnalytics.Errors`).

  * `message` and `stack_trace` are cleaned by `MetriOwl.ProductAnalytics.PII` before they are stored (e-mail and IP
    addresses, card and phone numbers, tokens). `fingerprint` groups reports of the same error (type and the first
    stack frames without addresses).
  * `severity` is `fatal`, `error` or `""`, `kind` is `crash`, `unhandled`, `taskException`, `handled` or `""`
    (unknown values become `""`, the report is never rejected for them).
  * Deleted with the raw events (`pa_settings.raw_retention_days`) and with the app.
  """
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.ProductAnalytics,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "pa_errors"
    repo MetriOwl.Repo

    migration_defaults id: "fragment(\"gen_random_uuid()::text\")"

    references do
      reference :app, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["app_id", "day"], name: "pa_errors_app_day_idx"
      index ["app_id", "fingerprint", "day"], name: "pa_errors_app_fingerprint_idx"
      index ["app_id", "session_id"], name: "pa_errors_app_session_idx"
      index ["day"], name: "pa_errors_day_idx"
    end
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

    # Written only by ingestion and maintenance (system actor).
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
    attribute :key_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :occurred_at, :utc_datetime_usec, allow_nil?: false, public?: true
    attribute :received_at, :utc_datetime_usec, allow_nil?: false, public?: true
    attribute :day, :date, allow_nil?: false, public?: true
    attribute :error_type, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :message, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :stack_trace, :string,
      allow_nil?: false,
      default: "",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :fingerprint, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :severity, :string,
      allow_nil?: false,
      default: "",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :kind, :string,
      allow_nil?: false,
      default: "",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :platform, :string,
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

    attribute :sdk_version, :string,
      allow_nil?: false,
      default: "",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :session_id, :string,
      allow_nil?: false,
      default: "",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :country_code, :string,
      allow_nil?: false,
      default: "",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :is_debug, :boolean, allow_nil?: false, default: false, public?: true
  end

  relationships do
    belongs_to :app, MetriOwl.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
