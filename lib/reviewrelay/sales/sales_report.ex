defmodule ReviewRelay.Sales.SalesReport do
  @moduledoc "Table `sales_reports`. Periodic performance reports. `finance_json` is a financial field (field policy); everything else needs app access."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Sales,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "sales_reports"
    repo ReviewRelay.Repo

    references do
      reference :app, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["period_start", "kind"], name: "sales_reports_period_idx"
    end

    identity_index_names sales_reports_unique: "sales_reports_unique"
  end

  field_policies do
    # Financial data is protected separately: proceeds, prices and revenue only for `Actor.financial?/1`.
    field_policy [:finance_json] do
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
      upsert_identity :sales_reports_unique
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
    validate one_of(:kind, ["weekly", "monthly"])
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

    attribute :kind, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :app_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :period_start, :date, allow_nil?: false, public?: true
    attribute :period_end, :date, allow_nil?: false, public?: true

    attribute :body_json, :string,
      allow_nil?: false,
      default: "{}",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :finance_json, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :summary_text, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :recommendations_json, :string,
      allow_nil?: false,
      default: "[]",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :ai_summary, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :ai_model, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :delivered_at, :utc_datetime_usec, allow_nil?: true, public?: true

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
    identity :sales_reports_unique, [:kind, :period_start, :app_id], nils_distinct?: false
  end
end
