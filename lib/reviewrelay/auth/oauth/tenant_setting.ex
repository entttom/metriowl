defmodule ReviewRelay.Auth.OAuth.TenantSetting do
  @moduledoc """
  Server-wide table `oauth_tenant_settings`: whether the users of a tenant may connect AI apps (Claude, ChatGPT …) to
  the MCP endpoint by signing in. Off unless a tenant admin switched it on; switching it off ends every connection
  of the tenant. System actor only (the admin check is in `ReviewRelay.Auth.OAuth.set_enabled/3`).
  """
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Control,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "oauth_tenant_settings"
    repo ReviewRelay.Repo

    references do
      reference :tenant, on_delete: :delete
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    # Security state of the OAuth server: written and read only by `ReviewRelay.Auth.OAuth` (system actor).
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
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :tenant, ReviewRelay.Control.Tenant,
      source_attribute: :tenant_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
