defmodule ReviewRelay.Sales.SalesProduct do
  @moduledoc "Table `sales_products`. Product metadata discovered in reports (apps, in-app purchases, subscriptions)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Sales,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "sales_products"
    repo ReviewRelay.Repo

    references do
      reference :source, on_delete: :delete, index?: false
      reference :app, on_delete: :nilify, index?: false
    end

    custom_indexes do
      index ["app_id"], name: "sales_products_app_idx"
    end

    identity_index_names sales_products_unique: "sales_products_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    create :upsert do
      description "Idempotent write: inserts the row or updates the existing one with the same natural key."
      accept :*
      upsert? true
      upsert_identity :sales_products_unique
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
    validate one_of(:kind, ["app", "iap", "subscription", "bundle", "other"])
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

    attribute :source_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :sku, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :apple_identifier, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :title, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :product_type_identifier, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :kind, :string,
      allow_nil?: false,
      default: "other",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :parent_sku, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :app_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :first_seen_on, :date, allow_nil?: true, public?: true
    attribute :last_seen_on, :date, allow_nil?: true, public?: true

    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :source, ReviewRelay.Sales.SalesSource,
      source_attribute: :source_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :app, ReviewRelay.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :sales_products_unique, [:source_id, :sku]
  end
end
