defmodule ReviewRelay.ProductAnalytics.AppKey do
  @moduledoc """
  Table `pa_app_keys`: one Aptabase-compatible analytics app key (`A-SH-…`) per app and platform.

  The key is embedded in publicly distributed app binaries and is therefore **not a secret**: it is stored in clear
  text (admins can show and copy it) and only allows sending usage events of exactly this app. It never grants access
  to the dashboard, statistics, other apps or administration. `ReviewRelay.ProductAnalytics.Keys` manages keys (admins
  only, audited); the server-wide lookup `key → tenant` lives in `ReviewRelay.ProductAnalytics.KeyDirectory`.

  States: `active` (accepts events; a rotated key stays active until `expires_at`), `disabled` (temporarily rejects
  events, can be re-enabled), `revoked` (final, removed from the directory).
  """
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.ProductAnalytics,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  @statuses ~w(active disabled revoked)
  @platforms ~w(ios macos android other)

  def statuses, do: @statuses
  def platforms, do: @platforms

  postgres do
    table "pa_app_keys"
    repo ReviewRelay.Repo

    migration_defaults id: "fragment(\"gen_random_uuid()::text\")"

    references do
      reference :app, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["app_id", "platform"], name: "pa_app_keys_app_idx"
    end

    identity_index_names pa_app_keys_key_unique: "pa_app_keys_key_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    # Keys are managed and shown on the admin settings page only.
    policy always() do
      forbid_unless ReviewRelay.Policies.Checks.TenantAdmin
      authorize_if {ReviewRelay.Policies.Checks.AccessibleApp, attribute: :app_id}
    end
  end

  validations do
    validate one_of(:status, @statuses)
    validate one_of(:platform, @platforms)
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
    attribute :key, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :platform, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :label, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :status, :string,
      allow_nil?: false,
      default: "active",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :telemetry_integration_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :replaced_by_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :created_by, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :expires_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :disabled_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :revoked_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :last_used_at, :utc_datetime_usec, allow_nil?: true, public?: true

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

  identities do
    identity :pa_app_keys_key_unique, [:key]
  end
end
