defmodule ReviewRelay.ASO.AsoListing do
  @moduledoc "Table `aso_listings`. Current store listing per app, store and locale (read from the store API or entered manually)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.ASO,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "aso_listings"
    repo ReviewRelay.Repo

    references do
      reference :app, on_delete: :delete, index?: false
    end

    identity_index_names aso_listings_unique: "aso_listings_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    create :upsert do
      description "Idempotent write: inserts the row or updates the existing one with the same natural key."
      accept :*
      upsert? true
      upsert_identity :aso_listings_unique
      upsert_fields {:replace_all_except, [:id, :created_at]}
    end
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
    validate one_of(:source, ["api", "manual"])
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
    attribute :locale, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :name, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :subtitle, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :description, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :keywords, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :promotional_text, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :whats_new, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :short_description, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :marketing_url, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :support_url, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :version_label, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :source, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :content_hash, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :fetched_at, :utc_datetime_usec, allow_nil?: true, public?: true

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
    identity :aso_listings_unique, [:app_id, :store, :locale]
  end
end
