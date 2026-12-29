defmodule MetriOwl.Support.Message do
  @moduledoc """
  Table `support_messages`: one message of a conversation. `author_kind` is `user` (the installation), `team` or
  `system` (automatic replies, closing messages).

  * `internal` messages are team notes and are never delivered to the app; `hidden` messages (shadow-ban) are
    excluded from the default read action (`MetriOwl.Support.Preparations.ExcludeHidden`).
  * `diagnostics`: snapshot of the diagnostic context at send time (version, build, platform, OS, feature state, the
    last event names of the session, the last errors; without consent only platform and version), `app_state`: the
    app's own state after PII masking. Both are kept here so they stay visible after old events were deleted.
  * `app_id` repeats the app of the conversation so the access policies can filter by app; it is checked against the
    conversation on create (`MetriOwl.Support.Checks.ParentApp`).
  * `idempotency_key`: unique per conversation; a repeated send does not create a second message.

  * `external_id` / `external_author`: for GitHub conversations the id of the comment (`issue:<id>` for the issue
    text) and the GitHub login of its author; unique per conversation, so a webhook echo of a reply sent from
    MetriOwl does not create a second message. GitHub comments follow edits on GitHub (system `:update`).

  Messages of in-app conversations are never edited after sending. The team writes through `:reply` (Editor, Admin); the app endpoints run as
  the system actor.
  """
  use Ash.Resource,
    otp_app: :metriowl,
    primary_read_warning?: false,
    domain: MetriOwl.Support,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "support_messages"
    repo MetriOwl.Repo

    migration_defaults id: "fragment(\"gen_random_uuid()::text\")",
                       internal: "false",
                       hidden: "false",
                       diagnostics: "fragment(\"'{}'::jsonb\")",
                       app_state: "fragment(\"'{}'::jsonb\")"

    references do
      reference :app, on_delete: :delete, index?: false
      reference :conversation, on_delete: :delete, index?: false
      reference :author_user, on_delete: :nilify, index?: false
    end

    check_constraints do
      check_constraint :author_kind, "support_messages_author_kind_check",
        check: "author_kind IN('user','team','system')",
        message: "is invalid"
    end

    custom_indexes do
      index ["conversation_id", "created_at"], name: "support_messages_conversation_idx"
      index ["app_id", "created_at"], name: "support_messages_app_idx"
    end

    identity_index_names support_messages_idempotency: "support_messages_idempotency",
                         support_messages_external: "support_messages_external"
  end

  actions do
    defaults create: :*

    read :read do
      primary? true
      argument :include_hidden, :boolean, allow_nil?: false, default: false
      prepare MetriOwl.Support.Preparations.ExcludeHidden
    end

    # Record lookup of updates and deletes must not drop hidden rows; only the system actor may call it (policy below).
    read :read_any do
      description "All rows including hidden ones; system use only."
    end

    destroy :destroy do
      primary? true
      atomic_upgrade_with :read_any
    end

    update :update do
      description "Follows an edited GitHub comment; system use only."
      primary? true
      accept [:body, :external_author]
      atomic_upgrade_with :read_any
    end

    update :adopt do
      description "A GitHub comment turned out to be written by a member (account connected later); system use only."
      accept [:author_user_id]
      change set_attribute(:author_kind, "team")
      atomic_upgrade_with :read_any
    end

    create :reply do
      description "A reply or internal note of a team member (author kind `team`, author = the acting user)."
      accept [:conversation_id, :app_id, :body, :internal, :idempotency_key, :external_id, :external_author]
      change set_attribute(:author_kind, "team")

      change fn changeset, context ->
        user_id = if match?(%MetriOwl.Actor{kind: :user}, context.actor), do: context.actor.user_id
        Ash.Changeset.force_change_attribute(changeset, :author_user_id, user_id)
      end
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

    policy [action(:read), MetriOwl.Support.Checks.HiddenRequested] do
      authorize_if MetriOwl.Policies.Checks.TenantAdmin
    end

    policy action(:reply) do
      forbid_unless MetriOwl.Policies.Checks.TenantEditor
      authorize_if {MetriOwl.Support.Checks.ParentApp, parent: MetriOwl.Support.Conversation, key: :conversation_id}
    end

    policy action(:destroy) do
      forbid_unless MetriOwl.Policies.Checks.TenantAdmin
      authorize_if {MetriOwl.Policies.Checks.AccessibleApp, attribute: :app_id}
    end

    # Messages of the app, system messages, GitHub sync and retention are system work.
    policy action([:create, :update, :adopt]) do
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

    attribute :conversation_id, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :author_kind, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :author_user_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :body, :string,
      allow_nil?: false,
      default: "",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :internal, :boolean, allow_nil?: false, default: false, public?: true
    attribute :hidden, :boolean, allow_nil?: false, default: false, public?: true

    attribute :external_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :external_author, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :idempotency_key, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :diagnostics, :map, allow_nil?: false, default: %{}, public?: true
    attribute :app_state, :map, allow_nil?: false, default: %{}, public?: true
    create_timestamp :created_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :app, MetriOwl.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :conversation, MetriOwl.Support.Conversation,
      source_attribute: :conversation_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :author_user, MetriOwl.Accounts.User,
      source_attribute: :author_user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    has_many :attachments, MetriOwl.Support.Attachment, destination_attribute: :message_id, public?: true
  end

  identities do
    identity :support_messages_idempotency, [:conversation_id, :idempotency_key]
    identity :support_messages_external, [:conversation_id, :external_id]
  end
end
