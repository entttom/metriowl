defmodule ReviewRelay.Intelligence.FollowupCampaign do
  @moduledoc "Table `followup_campaigns` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Intelligence,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "followup_campaigns"
    repo ReviewRelay.Repo

    references do
      reference :created_by_user, on_delete: :nilify, index?: false
      reference :app, on_delete: :delete, index?: false
      reference :known_issue, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :status, "followup_campaigns_status_check_0",
        check: "status IN('pending','running','ready','partial','complete')",
        message: "is invalid"

      check_constraint :total_count, "followup_campaigns_total_count_check_1",
        check: "total_count>=0",
        message: "is invalid"

      check_constraint :draft_count, "followup_campaigns_draft_count_check_2",
        check: "draft_count>=0",
        message: "is invalid"

      check_constraint :failed_count, "followup_campaigns_failed_count_check_3",
        check: "failed_count>=0",
        message: "is invalid"
    end

    custom_indexes do
      index ["status", "updated_at"], name: "followup_campaigns_status_idx"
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
      authorize_if ReviewRelay.Intelligence.Checks.AppAccess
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

    attribute :known_issue_id, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :app_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :status, :string,
      allow_nil?: false,
      default: "pending",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :total_count, :integer, allow_nil?: false, default: 0, public?: true
    attribute :draft_count, :integer, allow_nil?: false, default: 0, public?: true
    attribute :failed_count, :integer, allow_nil?: false, default: 0, public?: true

    attribute :created_by_user_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :created_by_user, ReviewRelay.Accounts.User,
      source_attribute: :created_by_user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :app, ReviewRelay.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :known_issue, ReviewRelay.Intelligence.KnownIssue,
      source_attribute: :known_issue_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
