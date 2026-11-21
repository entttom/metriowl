defmodule ReviewRelay.ProductAnalytics.FeatureFlag do
  @moduledoc """
  Table `pa_feature_flags`: simple remote configuration values per app, read by apps with their analytics key at
  `GET /api/v0/feature-flags` (Aptabase-compatible). A flag is a `key` with a string `value` and an `environment`
  (`""` = all builds, `"debug"` or `"release"`). Disabled flags are not delivered. Admins write
  (`ReviewRelay.ProductAnalytics.Flags`, audited), members with app access read. Values are delivered to anyone who
  has the public app key – never put secrets into a flag.
  """
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.ProductAnalytics,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "pa_feature_flags"
    repo ReviewRelay.Repo

    migration_defaults id: "fragment(\"gen_random_uuid()::text\")"

    references do
      reference :app, on_delete: :delete, index?: false
    end

    identity_index_names pa_feature_flags_unique: "pa_feature_flags_unique"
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
      forbid_unless ReviewRelay.Policies.Checks.TenantAdmin
      authorize_if {ReviewRelay.Policies.Checks.AccessibleApp, attribute: :app_id}
    end
  end

  validations do
    validate one_of(:environment, ["", "debug", "release"])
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

    attribute :value, :string,
      allow_nil?: false,
      default: "",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :environment, :string,
      allow_nil?: false,
      default: "",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :description, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :enabled, :boolean, allow_nil?: false, default: true, public?: true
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
    identity :pa_feature_flags_unique, [:app_id, :key, :environment]
  end
end
