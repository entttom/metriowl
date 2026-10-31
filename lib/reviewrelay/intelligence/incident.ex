defmodule ReviewRelay.Intelligence.Incident do
  @moduledoc "Table `incidents` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Intelligence,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "incidents"
    repo ReviewRelay.Repo

    references do
      reference :known_issue, on_delete: :nilify, index?: false
      reference :label, on_delete: :nilify, index?: false
      reference :app, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :status, "incidents_status_check_0",
        check: "status IN('open','monitoring','resolved')",
        message: "is invalid"

      check_constraint :severity, "incidents_severity_check_1",
        check: "severity IN('warning','critical')",
        message: "is invalid"

      check_constraint :review_count, "incidents_review_count_check_2", check: "review_count>=0", message: "is invalid"

      check_constraint :github_state, "incidents_github_state_check_3",
        check: "github_state IS NULL OR github_state IN('open','closed')",
        message: "is invalid"
    end

    custom_indexes do
      index ["app_id", "github_issue_number", "github_synced_at"], name: "incidents_github_idx"
      index ["app_id", "status", "updated_at"], name: "incidents_app_status_idx"
      index ["app_id", "incident_key"], name: "incidents_active_key_unique", unique: true, where: "status!='resolved'"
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

    attribute :app_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :incident_key, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :title, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :summary, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :status, :string,
      allow_nil?: false,
      default: "open",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :severity, :string,
      allow_nil?: false,
      default: "warning",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :app_version, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :label_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :review_count, :integer, allow_nil?: false, default: 0, public?: true
    attribute :known_issue_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :github_issue_number, :integer, allow_nil?: true, public?: true

    attribute :github_issue_url, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :github_state, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :github_synced_at, :utc_datetime_usec, allow_nil?: true, public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
    attribute :resolved_at, :utc_datetime_usec, allow_nil?: true, public?: true
  end

  relationships do
    belongs_to :known_issue, ReviewRelay.Intelligence.KnownIssue,
      source_attribute: :known_issue_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :label, ReviewRelay.AI.ReviewLabel,
      source_attribute: :label_id,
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
