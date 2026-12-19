defmodule MetriOwl.Intelligence.FeedbackSource do
  @moduledoc """
  Table `feedback_sources` (ported from the SQLite schema of the Node.js version). Kinds `in_app` and `support_github`
  are the built-in sources of the support area (`MetriOwl.Intelligence.FeedbackHub.ensure_system_source/3`): one per
  app and kind, without endpoint, never polled, not creatable through the feedback source form. `support_github`
  holds the GitHub issues of the support inbox whose repository no feedback source polls.
  """
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Intelligence,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "feedback_sources"
    repo MetriOwl.Repo

    references do
      reference :app, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :kind, "feedback_sources_kind_check_0",
        check:
          "kind IN('support','website','beta','testflight','github_discussions','in_app','support_github','other')",
        message: "is invalid"
    end

    custom_indexes do
      index ["enabled", "kind", "app_id"], name: "feedback_sources_enabled_idx"
    end
  end

  field_policies do
    # Security review finding 10: secret columns only for the system actor and tenant admins.
    field_policy [:endpoint_encrypted, :token_encrypted] do
      authorize_if MetriOwl.Policies.Checks.SystemActor
      authorize_if MetriOwl.Policies.Checks.TenantAdmin
    end

    field_policy :* do
      authorize_if always()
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
      authorize_if {MetriOwl.Intelligence.Checks.AppAccess, allow_nil: false}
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

    attribute :app_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :name, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :kind, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :endpoint_encrypted, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :token_encrypted, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :enabled, :boolean, allow_nil?: false, default: true, public?: true
    attribute :last_polled_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :last_error, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
    attribute :github_backfill_page, :integer, allow_nil?: false, default: 1, public?: true
    attribute :github_backfill_complete, :boolean, allow_nil?: false, default: false, public?: true

    attribute :github_sync_cursor, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :github_sync_page, :integer, allow_nil?: false, default: 1, public?: true
  end

  relationships do
    belongs_to :app, MetriOwl.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
