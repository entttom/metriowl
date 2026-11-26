defmodule MetriOwl.ProductAnalytics.DailyRollup do
  @moduledoc """
  Table `pa_daily_rollups`: daily activity aggregates per app, written by `MetriOwl.ProductAnalytics.Rollup` from the
  raw events. They contain no installation or session ids and are kept after the raw events are deleted
  (`aggregate_retention_days`, 0 = forever).

  One row per (UTC day, platform, app version, OS name, debug flag); the row with `platform = app_version = os_name =
  "*"` holds the **exact** totals of the day. Distinct counts (`active_installations`, `sessions`) are exact per row
  and must never be summed over days. Summing them over versions of one day can count an installation that updated
  that day twice; the dashboard only does that for days outside the raw retention and says so.
  """
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.ProductAnalytics,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "pa_daily_rollups"
    repo MetriOwl.Repo

    migration_defaults id: "fragment(\"gen_random_uuid()::text\")"

    references do
      reference :app, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["app_id", "day"], name: "pa_daily_rollups_app_day_idx"
    end

    identity_index_names pa_daily_rollups_unique: "pa_daily_rollups_unique"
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
    attribute :day, :date, allow_nil?: false, public?: true
    attribute :platform, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :app_version, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :os_name, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :is_debug, :boolean, allow_nil?: false, default: false, public?: true
    attribute :events, :integer, allow_nil?: false, default: 0, public?: true
    attribute :sessions, :integer, allow_nil?: false, default: 0, public?: true
    attribute :active_installations, :integer, allow_nil?: false, default: 0, public?: true
    attribute :new_installations, :integer, allow_nil?: false, default: 0, public?: true
    attribute :events_with_installation, :integer, allow_nil?: false, default: 0, public?: true
    attribute :users, :integer, allow_nil?: false, default: 0, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :app, MetriOwl.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :pa_daily_rollups_unique, [:app_id, :day, :platform, :app_version, :os_name, :is_debug]
  end
end
