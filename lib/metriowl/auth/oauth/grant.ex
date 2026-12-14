defmodule MetriOwl.Auth.OAuth.Grant do
  @moduledoc """
  Server-wide table `oauth_grants`: one connected app of a tenant user ("Verbundene Apps", `kind` "mcp") or one
  signed-in device of the mobile apps (`kind` "device", with its `MetriOwl.Auth.OAuth.Device`). Holds the API scopes the
  user granted on the consent page (`api_scopes`), the account version at consent time (`user_version`, see
  `MetriOwl.Auth.Session.tenant_version/2`: a new password, role or MFA setup ends the connection) and the
  sliding/absolute refresh expiry. Tokens and codes hang off it and go with it.

  Reading: the user sees their own connections, a tenant admin those of their tenant. Writing only through
  `MetriOwl.Auth.OAuth` (system actor).
  """
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Control,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "oauth_grants"
    repo MetriOwl.Repo

    references do
      reference :tenant, on_delete: :delete, index?: true
      reference :client, on_delete: :delete, index?: true
    end

    custom_indexes do
      index ["tenant_id", "user_id"], name: "oauth_grants_user_idx"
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
      authorize_if expr(tenant_id == ^actor(:tenant_id) and user_id == ^actor(:user_id) and ^actor(:kind) == :user)
      authorize_if expr(tenant_id == ^actor(:tenant_id) and ^actor(:kind) == :user and ^actor(:role) == "admin")
    end

    policy action_type([:create, :update, :destroy]) do
      forbid_if always()
    end
  end

  attributes do
    uuid_primary_key :id
    attribute :tenant_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :user_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :kind, :string,
      allow_nil?: false,
      default: "mcp",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :client_name, :string, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :redirect_host, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :resource, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :scope, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :api_scopes, {:array, :string}, allow_nil?: false, default: [], public?: true

    attribute :user_version, :string,
      allow_nil?: false,
      sensitive?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :refresh_expires_at, :utc_datetime_usec, public?: true
    # Empty for device sessions: they slide without an absolute limit.
    attribute :absolute_expires_at, :utc_datetime_usec, public?: true
    attribute :revoked_at, :utc_datetime_usec, public?: true
    attribute :revoked_reason, :string, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :last_used_at, :utc_datetime_usec, public?: true
    attribute :last_used_ip, :string, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :created_ip, :string, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :tenant, MetriOwl.Control.Tenant,
      source_attribute: :tenant_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :client, MetriOwl.Auth.OAuth.Client, allow_nil?: false, public?: true
  end
end
