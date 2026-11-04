defmodule ReviewRelay.Sales.SalesSubscriptionEvent do
  @moduledoc "Table `sales_subscription_events`. SUBSCRIPTION_EVENT report rows (counts only, not financial)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Sales,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "sales_subscription_events"
    repo ReviewRelay.Repo

    references do
      reference :source, on_delete: :delete, index?: false
      reference :import, on_delete: :delete, index?: false
      reference :app, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["app_id", "event_date"], name: "sales_subscription_events_app_date_idx"
      index ["import_id"], name: "sales_subscription_events_import_idx"
    end

    identity_index_names sales_subscription_events_unique: "sales_subscription_events_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    create :upsert do
      description "Idempotent write: inserts the row or updates the existing one with the same natural key."
      accept :*
      upsert? true
      upsert_identity :sales_subscription_events_unique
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
    attribute :event_date, :date, allow_nil?: false, public?: true
    attribute :event, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :subscription_apple_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :subscription_name, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :duration, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :offer_type, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :country_code, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :device, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :cancellation_reason, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :quantity, :integer, allow_nil?: false, public?: true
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
    identity :sales_subscription_events_unique, [:source_id, :row_key]
  end
end
