defmodule MetriOwl.Accounts.ApiToken do
  @moduledoc "Table `api_tokens` (ported from the SQLite schema of the Node.js version, plus `created_via`)."
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Accounts,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "api_tokens"
    repo MetriOwl.Repo

    references do
      reference :user, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["user_id", "enabled", "created_at DESC"], name: "api_tokens_user_idx"
    end

    identity_index_names api_tokens_token_hash_unique: "api_tokens_token_hash_unique"
  end

  field_policies do
    # Security review finding 10: secret columns only for the system actor and tenant admins.
    field_policy [:token_hash] do
      authorize_if MetriOwl.Policies.Checks.SystemActor
      authorize_if MetriOwl.Policies.Checks.TenantAdmin
    end

    field_policy :* do
      authorize_if always()
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    update :revoke do
      accept []
      change set_attribute(:enabled, false)
      change set_attribute(:revoked_at, &DateTime.utc_now/0)
    end

    update :touch do
      accept [:last_used_at]
    end
  end

  policies do
    bypass MetriOwl.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if MetriOwl.Policies.Checks.TenantAdmin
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

    attribute :user_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :name, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :token_hash, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :token_prefix, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :scopes_json, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :enabled, :boolean, allow_nil?: false, default: true, public?: true
    attribute :expires_at, :utc_datetime_usec, allow_nil?: true, public?: true

    # `web` (created after step-up in the settings) or `api` (created by another credential, never `manage`).
    attribute :created_via, :string,
      allow_nil?: false,
      default: "web",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :last_used_at, :utc_datetime_usec, allow_nil?: true, public?: true
    create_timestamp :created_at, writable?: true, public?: true
    attribute :revoked_at, :utc_datetime_usec, allow_nil?: true, public?: true
  end

  relationships do
    belongs_to :user, MetriOwl.Accounts.User,
      source_attribute: :user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :api_tokens_token_hash_unique, [:token_hash]
  end
end
