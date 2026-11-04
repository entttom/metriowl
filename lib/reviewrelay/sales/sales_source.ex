defmodule ReviewRelay.Sales.SalesSource do
  @moduledoc "Table `sales_sources`. One data source per store account (Apple vendor number). Admin only; never exposes keys (they live on the connection)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Sales,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "sales_sources"
    repo ReviewRelay.Repo

    references do
      reference :connection, on_delete: :nilify, index?: false
    end

    custom_indexes do
      index ["connection_id"], name: "sales_sources_connection_idx"
    end

    identity_index_names sales_sources_unique: "sales_sources_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy always() do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end
  end

  validations do
    validate one_of(:store, ["apple"])
    validate one_of(:status, ["new", "backfilling", "ok", "attention", "error", "paused", "disconnected"])

    validate match(:vendor_number, ~r/\A\d{1,20}\z/),
      message: "must contain digits only",
      where: changing(:vendor_number)

    validate present(:vendor_number), where: [attribute_equals(:demo, false)]

    validate match(:finance_synced_through, ~r/\A\d{4}-(0[1-9]|1[0-2])\z/),
      message: "must be YYYY-MM",
      where: changing(:finance_synced_through)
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

    attribute :store, :string,
      allow_nil?: false,
      default: "apple",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :name, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :connection_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :vendor_number, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :enabled, :boolean, allow_nil?: false, default: true, public?: true
    attribute :sales_enabled, :boolean, allow_nil?: false, default: true, public?: true
    attribute :subscriptions_enabled, :boolean, allow_nil?: false, default: true, public?: true
    attribute :finance_enabled, :boolean, allow_nil?: false, default: false, public?: true
    attribute :analytics_enabled, :boolean, allow_nil?: false, default: false, public?: true
    attribute :demo, :boolean, allow_nil?: false, default: false, public?: true

    attribute :status, :string,
      allow_nil?: false,
      default: "new",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :capabilities_json, :string,
      allow_nil?: false,
      default: "{}",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :sales_synced_through, :date, allow_nil?: true, public?: true
    attribute :history_from, :date, allow_nil?: true, public?: true

    attribute :finance_synced_through, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :last_sync_started_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :last_success_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :last_error, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :last_error_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :rate_limited_until, :utc_datetime_usec, allow_nil?: true, public?: true

    attribute :analytics_json, :string,
      allow_nil?: false,
      default: "{}",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :resync_requested_at, :utc_datetime_usec, allow_nil?: true, public?: true

    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :connection, ReviewRelay.Reviews.AppStoreConnection,
      source_attribute: :connection_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :sales_sources_unique, [:store, :vendor_number]
  end
end
