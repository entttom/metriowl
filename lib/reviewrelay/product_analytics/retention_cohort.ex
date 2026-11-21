defmodule ReviewRelay.ProductAnalytics.RetentionCohort do
  @moduledoc """
  Table `pa_retention_cohorts`: final day-N retention of installation cohorts (installations first seen on
  `cohort_day`, UTC), per platform and `"*"` for all. Written by `ReviewRelay.ProductAnalytics.Rollup` once day 30 of
  a cohort is over, so cohorts stay available after the raw events are deleted. `d1`, `d7`, `d30` = installations of
  the cohort active on exactly that day after the first day.
  """
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.ProductAnalytics,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "pa_retention_cohorts"
    repo ReviewRelay.Repo

    migration_defaults id: "fragment(\"gen_random_uuid()::text\")"

    references do
      reference :app, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["app_id", "cohort_day"], name: "pa_retention_cohorts_app_day_idx"
    end

    identity_index_names pa_retention_cohorts_unique: "pa_retention_cohorts_unique"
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
    attribute :cohort_day, :date, allow_nil?: false, public?: true
    attribute :platform, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :size, :integer, allow_nil?: false, default: 0, public?: true
    attribute :d1, :integer, allow_nil?: false, default: 0, public?: true
    attribute :d7, :integer, allow_nil?: false, default: 0, public?: true
    attribute :d30, :integer, allow_nil?: false, default: 0, public?: true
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
    identity :pa_retention_cohorts_unique, [:app_id, :cohort_day, :platform]
  end
end
