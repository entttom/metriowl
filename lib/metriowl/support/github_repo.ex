defmodule MetriOwl.Support.GithubRepo do
  @moduledoc """
  Table `support_github_repos`: a GitHub repository of an app whose issues come into the support inbox (change
  `add-github-issues-inbox`). One row per repository and tenant (`repo` is unique: a repository is switched on for
  at most one app).

  * `enabled`: the switch "Issues in the inbox". Switching off keeps the row (and the conversations); the sync
    ignores it.
  * `synced_at`: cursor of the incremental sync (`since` of the GitHub list calls), `backfill_complete`: whether the
    open issues were taken over completely, `backfill_page`: where the takeover goes on, `last_error`: the last
    sync error in the user's words (shown on the settings page, never a token or upstream text).

  A row only counts while `MetriOwl.Reviews.Repositories` still lists the repository for the app
  (`MetriOwl.Support.GitHubIssues.active_repo/2`). Members read, tenant admins write, the sync runs as system actor.
  """
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Support,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "support_github_repos"
    repo MetriOwl.Repo

    migration_defaults id: "fragment(\"gen_random_uuid()::text\")",
                       enabled: "true",
                       backfill_complete: "false",
                       backfill_page: "1"

    references do
      reference :app, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["app_id"], name: "support_github_repos_app_idx"
    end

    identity_index_names support_github_repos_repo_unique: "support_github_repos_repo_unique"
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
      authorize_if {MetriOwl.Policies.Checks.AccessibleApp, attribute: :app_id}
    end

    policy action_type([:create, :update, :destroy]) do
      forbid_unless MetriOwl.Policies.Checks.TenantAdmin
      authorize_if {MetriOwl.Policies.Checks.AccessibleApp, attribute: :app_id}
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
    attribute :repo, :string, allow_nil?: false, constraints: [max_length: 200, trim?: true], public?: true
    attribute :enabled, :boolean, allow_nil?: false, default: true, public?: true
    attribute :synced_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :backfill_complete, :boolean, allow_nil?: false, default: false, public?: true
    attribute :backfill_page, :integer, allow_nil?: false, default: 1, public?: true
    attribute :last_error, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :app, MetriOwl.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :support_github_repos_repo_unique, [:repo]
  end
end
