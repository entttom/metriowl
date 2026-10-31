defmodule ReviewRelay.Notifications.ApprovalPolicy do
  @moduledoc "Table `approval_policies` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Notifications,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "approval_policies"
    repo ReviewRelay.Repo

    references do
      reference :app, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :priority_order, "approval_policies_priority_order_check_1",
        check: "priority_order BETWEEN 1 AND 10000",
        message: "is invalid"

      check_constraint :min_rating, "approval_policies_min_rating_check_2",
        check: "min_rating IS NULL OR min_rating BETWEEN 1 AND 5",
        message: "is invalid"

      check_constraint :max_rating, "approval_policies_max_rating_check_3",
        check: "max_rating IS NULL OR max_rating BETWEEN 1 AND 5",
        message: "is invalid"

      check_constraint :route, "approval_policies_route_check_4",
        check: "route IS NULL OR route IN('general','support','development')",
        message: "is invalid"

      check_constraint :quality_status, "approval_policies_quality_status_check_5",
        check: "quality_status IS NULL OR quality_status IN('pass','warning','block')",
        message: "is invalid"

      check_constraint :author_role, "approval_policies_author_role_check_6",
        check: "author_role IS NULL OR author_role IN('admin','editor','viewer')",
        message: "is invalid"
    end

    custom_indexes do
      index ["enabled", "priority_order", "app_id"], name: "approval_policies_enabled_idx"
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    create :save do
      description "Creates an approval rule (admin; normalized like saveApprovalPolicy)."
      accept [:app_id, :name, :enabled, :label_slug, :route, :quality_status, :author_role, :require_admin]
      argument :priority_order, :term
      argument :min_rating, :term
      argument :max_rating, :term
      change ReviewRelay.Notifications.Changes.ApprovalPolicyFields
      change {ReviewRelay.Notifications.Changes.Audit, event: "approval_policy.created", entity_type: "approval_policy"}
    end

    update :edit do
      description "Updates an approval rule (admin)."
      require_atomic? false
      accept [:app_id, :name, :enabled, :label_slug, :route, :quality_status, :author_role, :require_admin]
      argument :priority_order, :term
      argument :min_rating, :term
      argument :max_rating, :term
      change ReviewRelay.Notifications.Changes.ApprovalPolicyFields
      change {ReviewRelay.Notifications.Changes.Audit, event: "approval_policy.updated", entity_type: "approval_policy"}
    end

    destroy :remove do
      description "Deletes an approval rule (admin)."
      require_atomic? false
      change {ReviewRelay.Notifications.Changes.Audit, event: "approval_policy.deleted", entity_type: "approval_policy"}
    end
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end

    policy action([:save, :edit, :remove]) do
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
    attribute :route, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :quality_status, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :author_role, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :require_admin, :boolean, allow_nil?: false, default: true, public?: true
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
end
