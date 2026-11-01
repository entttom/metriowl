defmodule ReviewRelay.Control.TenantAIPolicy do
  @moduledoc """
  Table `tenant_ai_policies`: what the server administrator decided for one tenant. A missing row means "server
  access allowed, default limit".

    * `server_access_allowed` – whether the tenant may use the server AI access.
    * `limit_mode` – `"default"` (the server default limit), `"custom"` (`monthly_limit_usd`) or `"unlimited"`.
  """
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Control,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "tenant_ai_policies"
    repo ReviewRelay.Repo

    references do
      reference :tenant, on_delete: :delete
    end
  end

  actions do
    defaults [:read, :destroy, update: :*]

    create :upsert do
      accept [:tenant_id, :server_access_allowed, :limit_mode, :monthly_limit_usd]
      upsert? true
      upsert_fields [:server_access_allowed, :limit_mode, :monthly_limit_usd, :updated_at]
    end
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy always() do
      authorize_if ReviewRelay.Policies.Checks.ServerAdmin
    end
  end

  attributes do
    attribute :server_access_allowed, :boolean, allow_nil?: false, default: true, public?: true

    attribute :limit_mode, :string,
      allow_nil?: false,
      default: "default",
      constraints: [allow_empty?: false, trim?: true],
      public?: true

    attribute :monthly_limit_usd, :float, allow_nil?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :tenant, ReviewRelay.Control.Tenant,
      primary_key?: true,
      allow_nil?: false,
      attribute_type: :string,
      attribute_writable?: true,
      public?: true
  end
end
