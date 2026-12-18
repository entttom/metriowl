defmodule MetriOwl.Notifications.ReviewEscalation do
  @moduledoc "Table `review_escalations` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Notifications,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "review_escalations"
    repo MetriOwl.Repo

    references do
      reference :resolved_by_user, on_delete: :nilify, index?: false
      reference :created_by_user, on_delete: :restrict, index?: false
      reference :review, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :kind, "review_escalations_kind_check_0",
        check: "kind IN('support','development')",
        message: "is invalid"

      check_constraint :status, "review_escalations_status_check_1",
        check: "status IN('open','resolved')",
        message: "is invalid"
    end

    custom_indexes do
      index ["review_id", "status", "created_at"], name: "review_escalations_review_idx"
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    create :open do
      description "Opens an escalation (editors and admins)."
      accept [:review_id, :kind, :note, :created_by_user_id]
    end

    update :resolve do
      description "Resolves an escalation (editors and admins)."
      accept [:resolved_by_user_id]
      change set_attribute(:status, "resolved")
      change set_attribute(:resolved_at, &DateTime.utc_now/0)
    end
  end

  policies do
    bypass MetriOwl.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if MetriOwl.Policies.Checks.TenantMember
    end

    policy action([:open, :resolve]) do
      authorize_if MetriOwl.Policies.Checks.TenantEditor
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

    attribute :review_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :kind, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :note, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :status, :string,
      allow_nil?: false,
      default: "open",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :created_by_user_id, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :support_email_sent_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :github_issue_number, :integer, allow_nil?: true, public?: true

    # `owner/name` the issue was created in (change `add-multiple-github-repos`); state syncs read this, never the
    # app's current default repository.
    attribute :github_repo, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :github_issue_url, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :resolved_by_user_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :resolved_at, :utc_datetime_usec, allow_nil?: true, public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :resolved_by_user, MetriOwl.Accounts.User,
      source_attribute: :resolved_by_user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :created_by_user, MetriOwl.Accounts.User,
      source_attribute: :created_by_user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :review, MetriOwl.Reviews.Review,
      source_attribute: :review_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
