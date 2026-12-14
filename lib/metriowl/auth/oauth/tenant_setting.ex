defmodule MetriOwl.Auth.OAuth.TenantSetting do
  @moduledoc """
  Server-wide table `oauth_tenant_settings`: whether the users of a tenant may connect AI apps (Claude, ChatGPT …) to
  the MCP endpoint by signing in. Off unless a tenant admin switched it on; switching it off ends every connection
  of the tenant. `mobile_enabled`: whether the mobile apps may sign in (on by default; a missing row counts as on;
  off ends every device session). System actor only (the admin checks are in `MetriOwl.Auth.OAuth.set_enabled/3` and
  `MetriOwl.Auth.OAuth.Devices.set_enabled/3`).
  """
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Control,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "oauth_tenant_settings"
    repo MetriOwl.Repo

    references do
      reference :tenant, on_delete: :delete
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass MetriOwl.Policies.Checks.SystemActor do
      authorize_if always()
    end

    # Security state of the OAuth server: written and read only by `MetriOwl.Auth.OAuth` (system actor).
    policy always() do
      forbid_if always()
    end
  end

  attributes do
    attribute :tenant_id, :string,
      primary_key?: true,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :enabled, :boolean, allow_nil?: false, default: false, public?: true
    attribute :mobile_enabled, :boolean, allow_nil?: false, default: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :tenant, MetriOwl.Control.Tenant,
      source_attribute: :tenant_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
