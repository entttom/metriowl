defmodule ReviewRelay.ASO.AsoAnalysis do
  @moduledoc "Table `aso_analyses`. Rule-based listing analysis (score, findings, statistics). `locale` is nil for the overall result."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.ASO,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "aso_analyses"
    repo ReviewRelay.Repo

    references do
      reference :app, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["app_id", "store", "locale", "created_at"], name: "aso_analyses_listing_idx"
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

    policy action_type([:create, :update, :destroy]) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end
  end

  validations do
    validate one_of(:store, ["apple", "google_play"])
    validate compare(:score, greater_than_or_equal_to: 0)
    validate compare(:score, less_than_or_equal_to: 100)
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
    attribute :store, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :locale, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :listing_hash, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :score, :integer, allow_nil?: false, public?: true

    attribute :findings_json, :string,
      allow_nil?: false,
      default: "[]",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :stats_json, :string,
      allow_nil?: false,
      default: "{}",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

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
end
