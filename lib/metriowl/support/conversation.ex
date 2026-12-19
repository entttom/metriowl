defmodule MetriOwl.Support.Conversation do
  @moduledoc """
  Table `support_conversations`: one conversation between an installation and the team, below one app. The identity
  of the user is the installation (`installation_ref`); there are no accounts.

  * `category`: `problem`, `bug`, `idea`, `question`. `status`: `open`, `waiting_for_user`, `resolved`.
  * `hidden`: shadow-banned content. The default read action excludes it
    (`MetriOwl.Support.Preparations.ExcludeHidden`); `include_hidden: true` asks for it (tenant admins, system).
  * `last_message_at` / `last_team_message_at` / `user_read_at` drive the unread counter and the `ETag` of
    `GET /api/v0/support/state`; `rating` is `helpful` or `not_helpful`, asked once after `resolved`.
  * `feedback_item_id` links the feedback hub entry (no foreign key: the entry belongs to `intelligence` and is
    removed by `support`), `known_issue_id` the linked known issue (set null when the issue is deleted),
    `close_message_on_resolve` whether the users get a closing message when that issue is fixed.
  * `idempotency_key`: the `Idempotency-Key` of the request that created the conversation (unique per installation).
    This column is an addition to design.md section 2.
  * Read state of the team (`reads`, `MetriOwl.Support.ConversationRead`): the calculation `unread` (for the acting
    member) is the one rule the web inbox and the API share; `last_user_message_at` and `my_read_at` are its
    aggregates.

  * `channel`: `in_app` (an installation, `installation_ref` set) or `github` (an issue of a repository that is switched
    on for the inbox, change `add-github-issues-inbox`; no installation). The `github_*` columns describe the issue:
    `github_issue_id` is GitHub's global id (unique), `github_state` is `open` or `closed`, `github_updated_at` the
    newest state taken over (older events change nothing). A GitHub conversation is unread for every member who never
    opened it, whoever answered last; reopening the issue on GitHub clears all read marks, so it is unread again.

  Written by the app endpoints (system actor); editors change status, assignee and the known issue link, admins
  delete.
  """
  use Ash.Resource,
    otp_app: :metriowl,
    primary_read_warning?: false,
    domain: MetriOwl.Support,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "support_conversations"
    repo MetriOwl.Repo

    migration_defaults id: "fragment(\"gen_random_uuid()::text\")",
                       hidden: "false",
                       close_message_on_resolve: "false",
                       channel: "\"in_app\"",
                       github_labels: "[]"

    references do
      reference :app, on_delete: :delete, index?: false
      reference :installation, on_delete: :delete, index?: false
      reference :assignee, on_delete: :nilify, index?: false
      reference :known_issue, on_delete: :nilify, index?: false
    end

    check_constraints do
      check_constraint :category, "support_conversations_category_check",
        check: "category IN('problem','bug','idea','question')",
        message: "is invalid"

      check_constraint :status, "support_conversations_status_check",
        check: "status IN('open','waiting_for_user','resolved')",
        message: "is invalid"

      check_constraint :rating, "support_conversations_rating_check",
        check: "rating IS NULL OR rating IN('helpful','not_helpful')",
        message: "is invalid"

      check_constraint :channel, "support_conversations_channel_check",
        check:
          "channel IN('in_app','github') AND (channel <> 'in_app' OR installation_ref IS NOT NULL) AND " <>
            "(channel <> 'github' OR (github_repo IS NOT NULL AND github_issue_id IS NOT NULL AND " <>
            "github_issue_number IS NOT NULL AND github_state IN('open','closed')))",
        message: "is invalid"
    end

    custom_indexes do
      index ["app_id", "hidden", "last_message_at DESC"], name: "support_conversations_inbox_idx"
      index ["app_id", "status", "last_message_at DESC"], name: "support_conversations_status_idx"
      index ["installation_ref", "last_message_at DESC"], name: "support_conversations_installation_idx"
      index ["assignee_id"], name: "support_conversations_assignee_idx", where: "assignee_id IS NOT NULL"
      index ["known_issue_id"], name: "support_conversations_known_issue_idx", where: "known_issue_id IS NOT NULL"
      index ["last_message_at"], name: "support_conversations_retention_idx"
      index ["github_repo"], name: "support_conversations_github_repo_idx", where: "github_repo IS NOT NULL"
    end

    identity_index_names support_conversations_idempotency: "support_conversations_idempotency",
                         support_conversations_github_issue: "support_conversations_github_issue"
  end

  actions do
    defaults create: :*

    read :read do
      primary? true
      argument :include_hidden, :boolean, allow_nil?: false, default: false
      prepare MetriOwl.Support.Preparations.ExcludeHidden
    end

    # Internal read for the record lookup of updates and deletes: updates re-read the record with their read action,
    # which must not drop hidden rows. Only the system actor may call it directly (policy below).
    read :read_any do
      description "All rows including hidden ones; system use only."
    end

    update :update do
      primary? true
      accept :*
      atomic_upgrade_with :read_any
    end

    update :team_update do
      description "Team changes: status, assignee, link to a known issue."
      accept [:status, :assignee_id, :known_issue_id, :close_message_on_resolve]
      atomic_upgrade_with :read_any
    end

    destroy :destroy do
      primary? true
      atomic_upgrade_with :read_any
    end
  end

  policies do
    bypass MetriOwl.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action(:read_any) do
      forbid_if always()
    end

    policy action(:read) do
      forbid_unless MetriOwl.Policies.Checks.TenantMember
      authorize_if {MetriOwl.Policies.Checks.AccessibleApp, attribute: :app_id}
    end

    # Hidden rows (blocked installations): tenant admins only.
    policy [action(:read), MetriOwl.Support.Checks.HiddenRequested] do
      authorize_if MetriOwl.Policies.Checks.TenantAdmin
    end

    policy action(:team_update) do
      forbid_unless MetriOwl.Policies.Checks.TenantEditor
      authorize_if {MetriOwl.Policies.Checks.AccessibleApp, attribute: :app_id}
    end

    policy action(:destroy) do
      forbid_unless MetriOwl.Policies.Checks.TenantAdmin
      authorize_if {MetriOwl.Policies.Checks.AccessibleApp, attribute: :app_id}
    end

    # Created and changed by the app endpoints and workers (system actor).
    policy action([:create, :update]) do
      forbid_if always()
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

    attribute :channel, :string,
      allow_nil?: false,
      default: "in_app",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :installation_ref, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :category, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :subject, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :status, :string,
      allow_nil?: false,
      default: "open",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :assignee_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :hidden, :boolean, allow_nil?: false, default: false, public?: true
    attribute :last_message_at, :utc_datetime_usec, allow_nil?: false, default: &DateTime.utc_now/0, public?: true
    attribute :last_team_message_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :user_read_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :rating, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :feedback_item_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :known_issue_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :close_message_on_resolve, :boolean, allow_nil?: false, default: false, public?: true

    attribute :idempotency_key, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :github_repo, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :github_issue_id, :integer, allow_nil?: true, public?: true
    attribute :github_issue_number, :integer, allow_nil?: true, public?: true
    attribute :github_state, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :github_labels, {:array, :string}, allow_nil?: false, default: [], public?: true
    attribute :github_author, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :github_updated_at, :utc_datetime_usec, allow_nil?: true, public?: true

    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :app, MetriOwl.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :installation, MetriOwl.Support.SupportInstallation,
      source_attribute: :installation_ref,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :assignee, MetriOwl.Accounts.User,
      source_attribute: :assignee_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :known_issue, MetriOwl.Intelligence.KnownIssue,
      source_attribute: :known_issue_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    has_many :messages, MetriOwl.Support.Message, destination_attribute: :conversation_id, public?: true
    has_many :reads, MetriOwl.Support.ConversationRead, destination_attribute: :conversation_id, public?: true
  end

  calculations do
    # Unread for the acting member: the newest user message is newer than the read state. Without a row (state
    # before the update) resolved in-app conversations are read and the others unread when the user wrote last (a
    # comment on a closed GitHub issue is news even when nobody opened the conversation yet).
    calculate :unread,
              :boolean,
              expr(
                not is_nil(last_user_message_at) and
                  ((not is_nil(my_read_at) and last_user_message_at > my_read_at) or
                     (is_nil(my_read_at) and
                        (channel == "github" or
                           (status != "resolved" and
                              (is_nil(last_team_message_at) or last_user_message_at > last_team_message_at)))))
              ) do
      public? true
    end
  end

  # Read state per team member (`MetriOwl.Support.ConversationRead`, task 9.4 of `add-mobile-app-foundation`).
  aggregates do
    max :last_user_message_at, :messages, :created_at do
      description "Time of the newest message of the user (internal notes excluded)."
      filter expr(author_kind == "user" and internal == false)
      public? true
    end

    max :my_read_at, :reads, :read_at do
      description "When the acting member last opened or marked the conversation as read."
      filter expr(user_id == ^actor(:user_id))
      public? true
    end
  end

  identities do
    identity :support_conversations_idempotency, [:installation_ref, :idempotency_key]
    identity :support_conversations_github_issue, [:github_issue_id]
  end
end
