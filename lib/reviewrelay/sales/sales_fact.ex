defmodule ReviewRelay.Sales.SalesFact do
  @moduledoc "Table `sales_facts`. Normalised Sales/Summary rows, one per report row. Proceeds and prices are financial fields (field policy)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Sales,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "sales_facts"
    repo ReviewRelay.Repo

    custom_indexes do
      index [:report_date]
    end

    references do
      reference :source, on_delete: :delete, index?: false
      reference :import, on_delete: :delete, index?: false
      reference :app, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["app_id", "report_date"], name: "sales_facts_app_date_idx"
      index ["source_id", "report_date"], name: "sales_facts_source_date_idx"
      index ["import_id"], name: "sales_facts_import_idx"
    end

    migration_types developer_proceeds: {:decimal, 18, 4},
                    customer_price: {:decimal, 18, 4},
                    proceeds_total: {:decimal, 18, 4},
                    customer_total: {:decimal, 18, 4}

    identity_index_names sales_facts_unique: "sales_facts_unique"
  end

  field_policies do
    # Financial data is protected separately: proceeds, prices and revenue only for `Actor.financial?/1`.
    field_policy [:developer_proceeds, :customer_price, :proceeds_total, :customer_total] do
      authorize_if ReviewRelay.Sales.Checks.Financial
    end

    field_policy :* do
      authorize_if always()
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    create :upsert do
      description "Idempotent write: inserts the row or updates the existing one with the same natural key."
      accept :*
      upsert? true
      upsert_identity :sales_facts_unique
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
    validate one_of(:product_kind, ["download", "redownload", "update", "iap", "subscription", "other"])
    validate one_of(:platform, ["ios", "macos", "tvos", "visionos", "android", "other"])
    validate one_of(:subscription, ["new", "renew"])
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
    attribute :import_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :app_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :report_date, :date, allow_nil?: false, public?: true
    attribute :begin_date, :date, allow_nil?: true, public?: true
    attribute :end_date, :date, allow_nil?: true, public?: true
    attribute :sku, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :apple_identifier, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :parent_identifier, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :title, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :version, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :product_type_identifier, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :product_kind, :string,
      allow_nil?: false,
      default: "other",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :units, :integer, allow_nil?: false, public?: true
    attribute :developer_proceeds, ReviewRelay.Sales.Types.Amount, allow_nil?: true, public?: true

    attribute :proceeds_currency, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :customer_price, ReviewRelay.Sales.Types.Amount, allow_nil?: true, public?: true

    attribute :customer_currency, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :country_code, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :device, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :supported_platforms, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :platform, :string,
      allow_nil?: false,
      default: "other",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :subscription, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :period, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :category, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :proceeds_reason, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :preserved_pricing, :boolean, allow_nil?: false, default: false, public?: true
    attribute :client, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :order_type, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :promo_code, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :proceeds_total, ReviewRelay.Sales.Types.Amount, allow_nil?: true, public?: true
    attribute :customer_total, ReviewRelay.Sales.Types.Amount, allow_nil?: true, public?: true
    attribute :row_key, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :source, ReviewRelay.Sales.SalesSource,
      source_attribute: :source_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :import, ReviewRelay.Sales.SalesImport,
      source_attribute: :import_id,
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
    identity :sales_facts_unique, [:source_id, :row_key]
  end
end
