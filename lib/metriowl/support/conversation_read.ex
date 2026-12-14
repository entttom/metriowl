defmodule MetriOwl.Support.ConversationRead do
  @moduledoc """
  Table `support_conversation_reads`: the read state of one team member for one conversation (`read_at`), unique per
  pair (`conversation_id`, `user_id`). Change `add-mobile-app-foundation`, task 9.4.

  A conversation is unread for a member when the newest message of the user (`author_kind` `user`, not internal) is
  newer than `read_at`. Without a row the status decides (the starting state after the update, without a data
  migration): resolved conversations count as read, others as unread when the newest message that is not an internal
  note is one of the user. The rule lives in `MetriOwl.Support.Conversation` (calculation `unread`); the web inbox
  and the API read it from there, so both show the same state.

  `app_id` repeats the app of the conversation so the policies can check access on the row itself.

  * Read: the own rows of a tenant member for an accessible app (nobody reads the state of others).
  * `:mark` (upsert on the pair): a member marks a conversation of an accessible app as read for themselves; the
    user comes from the actor, never from the input (`MetriOwl.Support.ReadState.mark/3`).
  * Deleted with the conversation, the app and the user (foreign keys).
  """
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Support,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "support_conversation_reads"
    repo MetriOwl.Repo

    migration_defaults id: "fragment(\"gen_random_uuid()::text\")"

    references do
      reference :app, on_delete: :delete, index?: false
      reference :conversation, on_delete: :delete, index?: false
      reference :user, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["user_id"], name: "support_conversation_reads_user_idx"
    end

    identity_index_names support_conversation_reads_unique: "support_conversation_reads_unique"
  end

  actions do
    defaults [:read, :destroy]

    create :mark do
      description "Marks a conversation as read for the acting member (upsert on conversation and user)."
      accept [:conversation_id, :app_id, :read_at]
      upsert? true
      upsert_identity :support_conversation_reads_unique
      upsert_fields [:read_at, :updated_at]

      change fn changeset, context ->
        user_id = if match?(%MetriOwl.Actor{}, context.actor), do: context.actor.user_id
        Ash.Changeset.force_change_attribute(changeset, :user_id, user_id)
      end
    end
  end

  policies do
    bypass MetriOwl.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      forbid_unless MetriOwl.Policies.Checks.TenantMember
      forbid_unless {MetriOwl.Policies.Checks.AccessibleApp, attribute: :app_id}
      authorize_if expr(user_id == ^actor(:user_id))
    end

    policy action(:mark) do
      forbid_unless MetriOwl.Policies.Checks.TenantMember
      authorize_if {MetriOwl.Support.Checks.ParentApp, parent: MetriOwl.Support.Conversation, key: :conversation_id}
    end

    policy action_type(:destroy) do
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

    attribute :user_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :read_at, :utc_datetime_usec, allow_nil?: false, default: &DateTime.utc_now/0, public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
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

    belongs_to :user, MetriOwl.Accounts.User,
      source_attribute: :user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :support_conversation_reads_unique, [:conversation_id, :user_id]
  end
end
