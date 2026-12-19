defmodule MetriOwl.Settings.GithubUserConnection do
  @moduledoc """
  Table `github_user_connections`: the GitHub account a member connected through the GitHub App of the tenant
  (user authorization, change `add-github-issues-inbox`). Replies, closing and reopening of GitHub conversations run
  with this member's user access token, so they appear under the member's GitHub name.

  * At most one connection per member (`user_id` unique). `github_user_id` / `github_login` identify the account
    (comments written on github.com by this account count as team messages).
  * `access_token_encrypted` / `refresh_token_encrypted`: `v2t.` secrets (`MetriOwl.Crypto.encrypt_secret/2`), with
    their expiry. `MetriOwl.Settings.GithubUserAuth.token/2` renews under a row lock.

  A member reads and removes only the own row; only the system actor writes (OAuth callback, renewal) and reads
  the token columns.
  """
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Settings,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "github_user_connections"
    repo MetriOwl.Repo

    migration_defaults id: "fragment(\"gen_random_uuid()::text\")"

    references do
      reference :user, on_delete: :delete, index?: false
    end

    identity_index_names github_user_connections_user_unique: "github_user_connections_user_unique"
  end

  field_policies do
    field_policy [:access_token_encrypted, :refresh_token_encrypted] do
      authorize_if MetriOwl.Policies.Checks.SystemActor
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

    policy action_type([:read, :destroy]) do
      forbid_unless MetriOwl.Policies.Checks.TenantMember
      authorize_if expr(user_id == ^actor(:user_id))
    end

    policy action_type([:create, :update]) do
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

    attribute :user_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :github_user_id, :integer, allow_nil?: false, public?: true
    attribute :github_login, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :access_token_encrypted, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :access_expires_at, :utc_datetime_usec, allow_nil?: true, public?: true

    attribute :refresh_token_encrypted, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :refresh_expires_at, :utc_datetime_usec, allow_nil?: true, public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :user, MetriOwl.Accounts.User,
      source_attribute: :user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :github_user_connections_user_unique, [:user_id]
  end
end
