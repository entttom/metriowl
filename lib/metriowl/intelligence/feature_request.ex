defmodule MetriOwl.Intelligence.FeatureRequest do
  @moduledoc "Table `feature_requests` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Intelligence,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "feature_requests"
    repo MetriOwl.Repo

    references do
      reference :app, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :status, "feature_requests_status_check_0",
        check: "status IN('requested','planned','in_progress','shipped')",
        message: "is invalid"

      check_constraint :review_count, "feature_requests_review_count_check_1",
        check: "review_count>=0",
        message: "is invalid"

      check_constraint :demand_score, "feature_requests_demand_score_check_2",
        check: "demand_score BETWEEN 0 AND 100",
        message: "is invalid"

      check_constraint :unique_territories, "feature_requests_unique_territories_check_3",
        check: "unique_territories>=0",
        message: "is invalid"

      check_constraint :unique_versions, "feature_requests_unique_versions_check_4",
        check: "unique_versions>=0",
        message: "is invalid"

      check_constraint :github_state, "feature_requests_github_state_check_5",
        check: "github_state IS NULL OR github_state IN('open','closed')",
        message: "is invalid"
    end

    custom_indexes do
      index ["app_id", "demand_score DESC", "updated_at DESC"], name: "feature_requests_demand_idx"
      index ["app_id", "status", "updated_at DESC"], name: "feature_requests_app_status_idx"

      index ["app_id", "request_key"],
        name: "feature_requests_active_key_unique",
        unique: true,
        where: "status!='shipped'"
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass MetriOwl.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      forbid_unless MetriOwl.Policies.Checks.TenantMember
      authorize_if MetriOwl.Intelligence.Checks.AppAccess
    end

    policy action_type([:create, :update, :destroy]) do
      authorize_if MetriOwl.Policies.Checks.TenantAdmin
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
    attribute :request_key, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :title, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :summary, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :status, :string,
      allow_nil?: false,
      default: "requested",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :review_count, :integer, allow_nil?: false, default: 0, public?: true
    attribute :demand_score, :float, allow_nil?: false, default: 0.0, public?: true
    attribute :growth_score, :float, allow_nil?: false, default: 0.0, public?: true
    attribute :unique_territories, :integer, allow_nil?: false, default: 0, public?: true
    attribute :unique_versions, :integer, allow_nil?: false, default: 0, public?: true
    attribute :last_scored_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :github_issue_number, :integer, allow_nil?: true, public?: true

    # `owner/name` the issue was created in (change `add-multiple-github-repos`); state syncs read this, never the
    # app's current default repository.
    attribute :github_repo, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :github_issue_url, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :github_state, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
    attribute :shipped_at, :utc_datetime_usec, allow_nil?: true, public?: true
  end

  relationships do
    belongs_to :app, MetriOwl.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
