defmodule ReviewRelay.ASO.AsoListingSnapshot do
  @moduledoc "Table `aso_listing_snapshots`. Change history of a listing, appended when the content hash differs from the latest one (when we saw it, not when it was published)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.ASO,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "aso_listing_snapshots"
    repo ReviewRelay.Repo

    references do
      reference :app, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["app_id", "store", "locale", "observed_at"], name: "aso_listing_snapshots_listing_idx"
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
    attribute :content_hash, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :fields_json, :string,
      allow_nil?: false,
      default: "{}",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :observed_at, :utc_datetime_usec, allow_nil?: false, default: &DateTime.utc_now/0, public?: true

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
