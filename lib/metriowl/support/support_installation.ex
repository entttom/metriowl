defmodule MetriOwl.Support.SupportInstallation do
  @moduledoc """
  Table `support_installations`: one row per installation of an app that registered for support
  (`POST /api/v0/support/register`). Conversations hang below it (`Conversation.installation_ref`).

  * `installation_id` is the id the app also sends to the usage analytics (scoped to the app); `secret_hash` is the
    SHA-256 hash of the installation secret that was handed out once at registration (never the secret itself, never
    readable except by the system actor).
  * `blocked_at` / `blocked_by`: silent shadow-ban set by a tenant admin (`:block`, `:unblock`). New content of a
    blocked installation is stored with `hidden: true`.
  * Deleted with its app, with the usage data of the installation (`MetriOwl.Support.Privacy`) and by the retention
    job; the delete cascades to conversations, messages, attachments, push tokens and announcement receipts.

  Written by the app endpoints (system actor); admins only block and unblock.
  """
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Support,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "support_installations"
    repo MetriOwl.Repo

    migration_defaults id: "fragment(\"gen_random_uuid()::text\")"

    references do
      reference :app, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["app_id", "last_seen_at"], name: "support_installations_app_seen_idx"

      index ["app_id", "blocked_at"],
        name: "support_installations_blocked_idx",
        where: "blocked_at IS NOT NULL"
    end

    identity_index_names support_installations_unique: "support_installations_unique"
  end

  field_policies do
    field_policy [:secret_hash] do
      authorize_if MetriOwl.Policies.Checks.SystemActor
    end

    field_policy :* do
      authorize_if always()
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    update :block do
      description "Blocks the installation (silent shadow-ban); the actor's user id is recorded."
      require_atomic? false
      accept []
      change set_attribute(:blocked_at, &DateTime.utc_now/0)

      change fn changeset, context ->
        user_id = if match?(%MetriOwl.Actor{kind: :user}, context.actor), do: context.actor.user_id
        Ash.Changeset.force_change_attribute(changeset, :blocked_by, user_id)
      end
    end

    update :unblock do
      description "Lifts the block (`MetriOwl.Support.Team.unblock/2` also shows the hidden content again)."
      accept []
      change set_attribute(:blocked_at, nil)
      change set_attribute(:blocked_by, nil)
    end
  end

  policies do
    bypass MetriOwl.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      forbid_unless MetriOwl.Policies.Checks.TenantMember
      authorize_if {MetriOwl.Policies.Checks.AccessibleApp, attribute: :app_id}
    end

    policy action([:block, :unblock]) do
      forbid_unless MetriOwl.Policies.Checks.TenantAdmin
      authorize_if {MetriOwl.Policies.Checks.AccessibleApp, attribute: :app_id}
    end

    # Registration, secrets, last-seen and deletion are system work (app endpoints, maintenance, privacy).
    policy action([:create, :update, :destroy]) do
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

    attribute :installation_id, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :secret_hash, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :platform, :string,
      allow_nil?: false,
      default: "",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :locale, :string,
      allow_nil?: false,
      default: "",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :blocked_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :blocked_by, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :announcement_push_opt_in, :boolean, allow_nil?: false, default: false, public?: true
    attribute :last_seen_at, :utc_datetime_usec, allow_nil?: false, default: &DateTime.utc_now/0, public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :app, MetriOwl.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    has_many :conversations, MetriOwl.Support.Conversation,
      destination_attribute: :installation_ref,
      public?: true
  end

  identities do
    identity :support_installations_unique, [:app_id, :installation_id]
  end
end
