defmodule ReviewRelay.Intelligence.TriageRule do
  @moduledoc "Table `triage_rules` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Intelligence,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "triage_rules"
    repo ReviewRelay.Repo

    references do
      reference :assign_user, on_delete: :nilify, index?: false
      reference :app, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :priority_order, "triage_rules_priority_order_check_1",
        check: "priority_order BETWEEN 1 AND 10000",
        message: "is invalid"

      check_constraint :min_rating, "triage_rules_min_rating_check_2",
        check: "min_rating IS NULL OR min_rating BETWEEN 1 AND 5",
        message: "is invalid"

      check_constraint :max_rating, "triage_rules_max_rating_check_3",
        check: "max_rating IS NULL OR max_rating BETWEEN 1 AND 5",
        message: "is invalid"

      check_constraint :priority, "triage_rules_priority_check_4",
        check: "priority IN('low','normal','high','urgent')",
        message: "is invalid"

      check_constraint :route, "triage_rules_route_check_5",
        check: "route IN('general','support','development')",
        message: "is invalid"

      check_constraint :snooze_hours, "triage_rules_snooze_hours_check_6",
        check: "snooze_hours IS NULL OR snooze_hours BETWEEN 1 AND 720",
        message: "is invalid"

      check_constraint :sla_hours, "triage_rules_sla_hours_check_7",
        check: "sla_hours IS NULL OR sla_hours BETWEEN 1 AND 720",
        message: "is invalid"
    end

    custom_indexes do
      index ["enabled", "priority_order", "app_id"], name: "triage_rules_enabled_idx"
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      forbid_unless ReviewRelay.Policies.Checks.TenantMember
      authorize_if {ReviewRelay.Intelligence.Checks.AppAccess, allow_nil: true}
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

    attribute :app_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :name, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :enabled, :boolean, allow_nil?: false, default: true, public?: true
    attribute :priority_order, :integer, allow_nil?: false, default: 100, public?: true
    attribute :min_rating, :integer, allow_nil?: true, public?: true
    attribute :max_rating, :integer, allow_nil?: true, public?: true
    attribute :label_slug, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :territory, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :review_status, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :assign_user_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :priority, :string,
      allow_nil?: false,
      default: "normal",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :route, :string,
      allow_nil?: false,
      default: "general",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :snooze_hours, :integer, allow_nil?: true, public?: true
    attribute :sla_hours, :integer, allow_nil?: true, public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :assign_user, ReviewRelay.Accounts.User,
      source_attribute: :assign_user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :app, ReviewRelay.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
