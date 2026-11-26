defmodule MetriOwl.ProductAnalytics.Setting do
  @moduledoc """
  Table `pa_settings`: one row (`id = "default"`) with the analytics settings of the tenant. Missing row = defaults
  (`MetriOwl.ProductAnalytics.Config.defaults/0`). Read by every member (the dashboard explains the retention),
  written by admins (`MetriOwl.ProductAnalytics.Config.update/2`, audited).
  """
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.ProductAnalytics,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "pa_settings"
    repo MetriOwl.Repo

    check_constraints do
      check_constraint :raw_retention_days, "pa_settings_raw_retention_check",
        check: "raw_retention_days BETWEEN 60 AND 730",
        message: "is invalid"

      check_constraint :aggregate_retention_days, "pa_settings_aggregate_retention_check",
        check: "aggregate_retention_days = 0 OR aggregate_retention_days BETWEEN 365 AND 3650",
        message: "is invalid"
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
      authorize_if MetriOwl.Policies.Checks.TenantMember
    end

    policy action_type([:create, :update, :destroy]) do
      authorize_if MetriOwl.Policies.Checks.TenantAdmin
    end
  end

  multitenancy do
    strategy :context
  end

  attributes do
    attribute :id, :string,
      primary_key?: true,
      allow_nil?: false,
      default: "default",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :raw_retention_days, :integer, allow_nil?: false, default: 180, public?: true
    attribute :aggregate_retention_days, :integer, allow_nil?: false, default: 0, public?: true
    attribute :store_debug_events, :boolean, allow_nil?: false, default: true, public?: true
    attribute :daily_event_limit, :integer, allow_nil?: false, default: 1_000_000, public?: true
    attribute :max_events_per_session, :integer, allow_nil?: false, default: 5000, public?: true
    attribute :feature_state_max_age_days, :integer, allow_nil?: false, default: 30, public?: true
    attribute :geo_enabled, :boolean, allow_nil?: false, default: false, public?: true
    attribute :user_hash_enabled, :boolean, allow_nil?: false, default: true, public?: true
    attribute :debug_raw_retention_days, :integer, allow_nil?: false, default: 0, public?: true
    attribute :max_errors_per_day, :integer, allow_nil?: false, default: 10_000, public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end
end
