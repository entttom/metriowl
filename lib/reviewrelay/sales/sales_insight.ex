defmodule ReviewRelay.Sales.SalesInsight do
  @moduledoc "Table `sales_insights`. Detected changes with evidence and confidence. Financial insights (`financial == true`) are invisible to non-financial actors."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Sales,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "sales_insights"
    repo ReviewRelay.Repo

    references do
      reference :app, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["state", "detected_at"], name: "sales_insights_state_idx"
      index ["app_id", "state"], name: "sales_insights_app_state_idx"
    end

    migration_types observed_value: {:decimal, 18, 4}, baseline_value: {:decimal, 18, 4}, change_pct: {:decimal, 18, 4}

    identity_index_names sales_insights_unique: "sales_insights_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    create :upsert do
      description "Idempotent write of a detected insight (key `insight_key`). Keeps state, notification and AI text of an existing row."
      accept :*
      upsert? true
      upsert_identity :sales_insights_unique

      upsert_fields [
        :app_id,
        :kind,
        :metric,
        :severity,
        :period_start,
        :period_end,
        :observed_value,
        :baseline_value,
        :change_pct,
        :currency,
        :sample_size,
        :confidence,
        :caveats_json,
        :evidence_json,
        :financial,
        :release_version,
        :updated_at
      ]
    end

    update :set_state do
      description "Acknowledge or resolve an insight (editors and admins)."
      accept [:state]
      change set_attribute(:resolved_at, nil), where: attribute_does_not_equal(:state, "resolved")
      change set_attribute(:resolved_at, &DateTime.utc_now/0), where: attribute_equals(:state, "resolved")
    end
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      forbid_unless ReviewRelay.Policies.Checks.TenantMember
      authorize_if {ReviewRelay.Policies.Checks.AccessibleApp, attribute: :app_id}
      # Workspace-wide technical notices (failed syncs) carry no figures of any app.
      authorize_if expr(is_nil(app_id) and kind == "sync_failure")
    end

    policy action_type([:read, :update, :destroy]) do
      authorize_if ReviewRelay.Sales.Checks.FinancialRows
    end

    policy action(:set_state) do
      forbid_unless ReviewRelay.Policies.Checks.TenantEditor
      authorize_if {ReviewRelay.Policies.Checks.AccessibleApp, attribute: :app_id, allow_nil: true}
    end

    policy action_type(:create) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end

    policy action([:update, :destroy]) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end
  end

  validations do
    validate one_of(:kind, [
               "sales_drop",
               "sales_surge",
               "downloads_drop",
               "downloads_surge",
               "conversion_decline",
               "rating_drop_after_release",
               "revenue_up_negative_reviews_up",
               "negative_reviews_sales_down",
               "release_effect",
               "sync_failure"
             ])

    validate one_of(:severity, ["info", "warning", "critical"])
    validate one_of(:state, ["open", "acknowledged", "resolved"])
    validate one_of(:confidence, ["low", "medium", "high"])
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

    attribute :insight_key, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :app_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :kind, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :metric, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :severity, :string,
      allow_nil?: false,
      default: "info",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :state, :string,
      allow_nil?: false,
      default: "open",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :period_start, :date, allow_nil?: false, public?: true
    attribute :period_end, :date, allow_nil?: false, public?: true
    attribute :observed_value, ReviewRelay.Sales.Types.Amount, allow_nil?: true, public?: true
    attribute :baseline_value, ReviewRelay.Sales.Types.Amount, allow_nil?: true, public?: true
    attribute :change_pct, ReviewRelay.Sales.Types.Amount, allow_nil?: true, public?: true
    attribute :currency, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :sample_size, :integer, allow_nil?: false, default: 0, public?: true

    attribute :confidence, :string,
      allow_nil?: false,
      default: "low",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :caveats_json, :string,
      allow_nil?: false,
      default: "[]",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :evidence_json, :string,
      allow_nil?: false,
      default: "{}",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :financial, :boolean, allow_nil?: false, default: false, public?: true

    attribute :release_version, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :ai_summary, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :ai_model, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :detected_at, :utc_datetime_usec, allow_nil?: false, default: &DateTime.utc_now/0, public?: true
    attribute :notified_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :resolved_at, :utc_datetime_usec, allow_nil?: true, public?: true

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
    identity :sales_insights_unique, [:insight_key]
  end
end
