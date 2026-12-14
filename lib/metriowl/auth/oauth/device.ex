defmodule MetriOwl.Auth.OAuth.Device do
  @moduledoc """
  Server-wide table `oauth_devices`: a device signed in with a MetriOwl app (`add-mobile-app-foundation`). Exactly
  one per device grant (`MetriOwl.Auth.OAuth.Grant` with `kind` "device"); it goes with the grant. The details come
  from the app (shown as plain text, never as markup); "last used" is the grant's `last_used_at`.

  Reading: a user sees their own devices, a tenant admin those of their tenant. Writing only through
  `MetriOwl.Auth.OAuth` and `MetriOwl.Auth.OAuth.Devices` (system actor).
  """
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Control,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "oauth_devices"
    repo MetriOwl.Repo

    references do
      reference :grant, on_delete: :delete
      reference :tenant, on_delete: :delete, index?: true
    end

    custom_indexes do
      index ["tenant_id", "user_id"], name: "oauth_devices_user_idx"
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
    attribute :name, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :platform, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :model, :string, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :app_version, :string, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :os_version, :string, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :locale, :string, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :tenant, MetriOwl.Control.Tenant,
      source_attribute: :tenant_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :grant, MetriOwl.Auth.OAuth.Grant, allow_nil?: false, public?: true
  end

  identities do
    identity :unique_grant, [:grant_id]
  end
end
