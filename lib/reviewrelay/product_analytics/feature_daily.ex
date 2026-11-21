defmodule ReviewRelay.ProductAnalytics.FeatureDaily do
  @moduledoc """
  Table `pa_feature_daily`: daily snapshot of the last known feature states (`ReviewRelay.ProductAnalytics.Rollup`):
  per (UTC day, feature key, app version) the number of installations whose newest state at the end of that day was
  at most `feature_state_max_age_days` old (`reporting`) and how many of them had the feature enabled (`enabled`).
  `app_version = "*"` is the total. Needed for the adoption trend: the current state alone has no history.
  """
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.ProductAnalytics,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "pa_feature_daily"
    repo ReviewRelay.Repo

    migration_defaults id: "fragment(\"gen_random_uuid()::text\")"

    references do
      reference :app, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["app_id", "day"], name: "pa_feature_daily_app_day_idx"
    end

    identity_index_names pa_feature_daily_unique: "pa_feature_daily_unique"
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
    attribute :feature_key, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :app_version, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :reporting, :integer, allow_nil?: false, default: 0, public?: true
    attribute :enabled, :integer, allow_nil?: false, default: 0, public?: true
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
    identity :pa_feature_daily_unique, [:app_id, :day, :feature_key, :app_version]
  end
end
