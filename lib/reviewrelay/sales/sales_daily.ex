defmodule ReviewRelay.Sales.SalesDaily do
  @moduledoc """
  Table `sales_daily`. Historical aggregation rebuilt from `sales_facts` per source and day. Proceeds are financial
  fields (field policy).

  **Money semantics.** `proceeds`, `refund_proceeds` and `customer_total` are `NULL` when the store reports no such
  amount (never `0`): Google Play reports charged amounts to buyers but no developer proceeds per sale, so its rows
  (`platform: "android"`) have `proceeds: nil` and `refund_proceeds: nil`. `customer_total` is in `customer_currency`
  when that is set (Google); an empty `customer_currency` means "in `proceeds_currency`" (Apple, where only rows whose
  customer currency equals the currency of proceeds are summed).
  """
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Sales,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "sales_daily"
    repo ReviewRelay.Repo

    custom_indexes do
      index [:report_date]
    end

    references do
      reference :source, on_delete: :delete, index?: false
      reference :app, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["app_id", "report_date"], name: "sales_daily_app_date_idx"
    end

    migration_types proceeds: {:decimal, 18, 4}, refund_proceeds: {:decimal, 18, 4}, customer_total: {:decimal, 18, 4}

    identity_index_names sales_daily_unique: "sales_daily_unique"
  end

  field_policies do
    # Financial data is protected separately: proceeds, prices and revenue only for `Actor.financial?/1`.
    field_policy [:proceeds, :refund_proceeds, :customer_total] do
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
      upsert_identity :sales_daily_unique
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
    validate one_of(:kind, ["download", "redownload", "update", "iap", "subscription", "other"])
    validate one_of(:platform, ["ios", "macos", "tvos", "visionos", "android", "other"])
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
    attribute :app_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :report_date, :date, allow_nil?: false, public?: true

    attribute :country_code, :string,
      allow_nil?: false,
      default: "",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :platform, :string,
      allow_nil?: false,
      default: "other",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :kind, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :proceeds_currency, :string,
      allow_nil?: false,
      default: "",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :customer_currency, :string,
      allow_nil?: false,
      default: "",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :units, :integer, allow_nil?: false, default: 0, public?: true
    attribute :gross_units, :integer, allow_nil?: false, default: 0, public?: true
    attribute :refund_units, :integer, allow_nil?: false, default: 0, public?: true
    attribute :transactions, :integer, allow_nil?: false, default: 0, public?: true
    attribute :proceeds, ReviewRelay.Sales.Types.Amount, allow_nil?: true, public?: true
    attribute :refund_proceeds, ReviewRelay.Sales.Types.Amount, allow_nil?: true, public?: true
    attribute :customer_total, ReviewRelay.Sales.Types.Amount, allow_nil?: true, public?: true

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
    identity :sales_daily_unique, [
      :source_id,
      :app_id,
      :report_date,
      :country_code,
      :platform,
      :kind,
      :proceeds_currency,
      :customer_currency
    ]
  end
end
