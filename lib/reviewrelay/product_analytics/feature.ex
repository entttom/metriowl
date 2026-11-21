defmodule ReviewRelay.ProductAnalytics.Feature do
  @moduledoc """
  Table `pa_features`: app functions whose adoption is measured. Not limited to fixed features: every app defines
  its own (`app_id` set) and `app_id = NULL` defines a feature for every app of the tenant.

  * `key` – the property name in the `feature_state` event (`absences: 1`), lower-case snake_case.
  * `usage_events` – event names that count as *using* the feature (`absence_created`, …), for the usage figures.
  * `feature_request_id` – optional link to a feature request (`ReviewRelay.Intelligence.FeatureRequest`).

  Admins write (`ReviewRelay.ProductAnalytics.Features`, audited), members with app access read.
  """
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.ProductAnalytics,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "pa_features"
    repo ReviewRelay.Repo

    migration_defaults id: "fragment(\"gen_random_uuid()::text\")"

    references do
      reference :app, on_delete: :delete, index?: false
    end

    identity_index_names pa_features_unique: "pa_features_unique"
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
      authorize_if {ReviewRelay.Policies.Checks.AccessibleApp, attribute: :app_id, allow_nil: true}
    end

    policy action_type([:create, :update, :destroy]) do
      forbid_unless ReviewRelay.Policies.Checks.TenantAdmin
      authorize_if {ReviewRelay.Policies.Checks.AccessibleApp, attribute: :app_id, allow_nil: true}
    end
  end

  validations do
    validate match(:key, ~r/^[a-z0-9][a-z0-9_.-]{0,49}$/)
    validate string_length(:label, min: 1, max: 80)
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

    attribute :app_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :key, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :label, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :description, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :usage_events, {:array, :string}, allow_nil?: false, default: [], public?: true

    attribute :feature_request_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :position, :integer, allow_nil?: false, default: 0, public?: true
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
    identity :pa_features_unique, [:app_id, :key], nils_distinct?: false
  end
end
