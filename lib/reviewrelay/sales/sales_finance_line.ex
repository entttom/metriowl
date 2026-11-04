defmodule ReviewRelay.Sales.SalesFinanceLine do
  @moduledoc """
  Table `sales_finance_lines`. Earnings lines per month: Apple Finance reports (`store: "apple"`, fiscal month) and
  Google Play earnings reports (`store: "google_play"`, calendar month in UTC; one line per transaction with
  `transaction_type` such as "Charge", "Charge refund", "Google fee", "Tax"; amounts in the merchant currency as the
  report gives them, signs kept). Financial only: read needs `Financial` and access to all apps.
  """
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Sales,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "sales_finance_lines"
    repo ReviewRelay.Repo

    references do
      reference :source, on_delete: :delete, index?: false
      reference :import, on_delete: :delete, index?: false
      reference :app, on_delete: :nilify, index?: false
    end

    custom_indexes do
      index ["source_id", "fiscal_month"], name: "sales_finance_lines_month_idx"
      index ["import_id"], name: "sales_finance_lines_import_idx"
      index ["app_id"], name: "sales_finance_lines_app_idx"
    end

    migration_types partner_share: {:decimal, 18, 4},
                    extended_partner_share: {:decimal, 18, 4},
                    customer_price: {:decimal, 18, 4}

    identity_index_names sales_finance_lines_unique: "sales_finance_lines_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    create :upsert do
      description "Idempotent write: inserts the row or updates the existing one with the same natural key."
      accept :*
      upsert? true
      upsert_identity :sales_finance_lines_unique
      upsert_fields {:replace_all_except, [:id, :created_at]}
    end
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      forbid_unless ReviewRelay.Policies.Checks.TenantMember
      forbid_unless ReviewRelay.Sales.Checks.Financial
      authorize_if ReviewRelay.Sales.Checks.AllApps
    end

    policy action_type([:create, :update, :destroy]) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end
  end

  validations do
    validate match(:fiscal_month, ~r/\A\d{4}-(0[1-9]|1[0-2])\z/),
      message: "must be YYYY-MM",
      where: changing(:fiscal_month)

    validate one_of(:sale_or_return, ["S", "R"])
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

    attribute :source_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :import_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :store, :string,
      allow_nil?: false,
      default: "apple",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :transaction_type, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :fiscal_month, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :region_code, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :start_date, :date, allow_nil?: true, public?: true
    attribute :end_date, :date, allow_nil?: true, public?: true
    attribute :sku, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :apple_identifier, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :title, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :product_type_identifier, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :country_of_sale, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :quantity, :integer, allow_nil?: false, public?: true
    attribute :partner_share, ReviewRelay.Sales.Types.Amount, allow_nil?: true, public?: true
    attribute :extended_partner_share, ReviewRelay.Sales.Types.Amount, allow_nil?: true, public?: true

    attribute :partner_share_currency, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :sale_or_return, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :customer_price, ReviewRelay.Sales.Types.Amount, allow_nil?: true, public?: true

    attribute :customer_currency, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :app_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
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
    identity :sales_finance_lines_unique, [:source_id, :row_key]
  end
end
