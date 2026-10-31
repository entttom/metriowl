defmodule ReviewRelay.Intelligence.KnownIssue do
  @moduledoc "Table `known_issues` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Intelligence,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "known_issues"
    repo ReviewRelay.Repo

    references do
      reference :app, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :status, "known_issues_status_check_0",
        check: "status IN('investigating','in_progress','fixed')",
        message: "is invalid"

      check_constraint :severity, "known_issues_severity_check_1",
        check: "severity IN('info','warning','critical')",
        message: "is invalid"

      check_constraint :github_state, "known_issues_github_state_check_2",
        check: "github_state IS NULL OR github_state IN('open','closed')",
        message: "is invalid"

      check_constraint :verification_status, "known_issues_verification_status_check_3",
        check: "verification_status IN('not_checked','monitoring','verified','regression')",
        message: "is invalid"

      check_constraint :recurrence_count, "known_issues_recurrence_count_check_4",
        check: "recurrence_count>=0",
        message: "is invalid"
    end

    custom_indexes do
      index ["app_id", "github_issue_number", "github_synced_at"], name: "known_issues_github_idx"
      index ["app_id", "status", "updated_at"], name: "known_issues_app_status_idx"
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
    attribute :title, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :description, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :status, :string,
      allow_nil?: false,
      default: "investigating",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :severity, :string,
      allow_nil?: false,
      default: "warning",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :affected_versions, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :fixed_version, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :response_guidance, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :github_issue_number, :integer, allow_nil?: true, public?: true

    attribute :github_issue_url, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :github_state, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :github_synced_at, :utc_datetime_usec, allow_nil?: true, public?: true

    attribute :verification_status, :string,
      allow_nil?: false,
      default: "not_checked",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :verification_checked_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :recurrence_count, :integer, allow_nil?: false, default: 0, public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
    attribute :resolved_at, :utc_datetime_usec, allow_nil?: true, public?: true
  end

  relationships do
    belongs_to :app, ReviewRelay.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
