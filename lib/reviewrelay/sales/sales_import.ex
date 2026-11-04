defmodule ReviewRelay.Sales.SalesImport do
  @moduledoc "Table `sales_imports`. Import reference per fetched report (traceability; the raw report is never stored). Admin only."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Sales,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "sales_imports"
    repo ReviewRelay.Repo

    references do
      reference :source, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["source_id", "status", "next_attempt_at"], name: "sales_imports_status_idx"
    end

    identity_index_names sales_imports_unique: "sales_imports_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    create :upsert do
      description "Idempotent write: inserts the row or updates the existing one with the same natural key."
      accept :*
      upsert? true
      upsert_identity :sales_imports_unique
      upsert_fields {:replace_all_except, [:id, :created_at]}
    end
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
    validate one_of(:kind, [
               "sales",
               "subscription_event",
               "subscription_state",
               "finance",
               "analytics",
               "google_sales",
               "google_earnings",
               "google_installs"
             ])

    validate one_of(:status, ["pending", "complete", "not_available", "partial", "error"])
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
    attribute :kind, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :frequency, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :period_start, :date, allow_nil?: false, public?: true
    attribute :period_end, :date, allow_nil?: false, public?: true

    attribute :discriminator, :string,
      allow_nil?: false,
      default: "",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :status, :string,
      allow_nil?: false,
      default: "pending",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :row_count, :integer, allow_nil?: false, default: 0, public?: true
    attribute :byte_size, :integer, allow_nil?: false, default: 0, public?: true
    attribute :checksum, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :revision, :integer, allow_nil?: false, default: 1, public?: true
    attribute :attempts, :integer, allow_nil?: false, default: 0, public?: true
    attribute :next_attempt_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :fetched_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :last_error, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :source, ReviewRelay.Sales.SalesSource,
      source_attribute: :source_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :sales_imports_unique, [:source_id, :kind, :frequency, :period_start, :discriminator]
  end
end
