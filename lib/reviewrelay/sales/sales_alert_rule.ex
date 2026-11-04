defmodule ReviewRelay.Sales.SalesAlertRule do
  @moduledoc "Table `sales_alert_rules`. Notification rules for sales insights. Readable by members (for their apps), writable by admins."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Sales,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "sales_alert_rules"
    repo ReviewRelay.Repo

    references do
      reference :app, on_delete: :delete, index?: false
    end

    migration_types threshold_pct: {:decimal, 18, 4}

    identity_index_names sales_alert_rules_unique: "sales_alert_rules_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    create :upsert do
      description "Idempotent write: inserts the row or updates the existing one with the same natural key."
      accept :*
      upsert? true
      upsert_identity :sales_alert_rules_unique
      upsert_fields {:replace_all_except, [:id, :created_at]}
    end
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      forbid_unless ReviewRelay.Policies.Checks.TenantMember
      authorize_if {ReviewRelay.Policies.Checks.AccessibleApp, attribute: :app_id, allow_nil: true}
    end

    policy action_type([:create, :update, :destroy]) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end
  end

  validations do
    validate one_of(:kind, [
               "revenue_drop",
               "download_change",
               "conversion_change",
               "post_release",
               "review_revenue_combo",
               "sync_failure"
             ])

    validate one_of(:min_severity, ["info", "warning", "critical"])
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
    attribute :enabled, :boolean, allow_nil?: false, default: true, public?: true
    attribute :threshold_pct, ReviewRelay.Sales.Types.Amount, allow_nil?: true, public?: true
    attribute :min_sample, :integer, allow_nil?: true, public?: true
    attribute :min_history_days, :integer, allow_nil?: true, public?: true
    attribute :cooldown_hours, :integer, allow_nil?: true, public?: true

    attribute :min_severity, :string,
      allow_nil?: false,
      default: "warning",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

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
    identity :sales_alert_rules_unique, [:kind, :app_id], nils_distinct?: false
  end
end
