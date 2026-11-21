defmodule ReviewRelay.ProductAnalytics.KeyDirectory do
  @moduledoc """
  Server-wide table `pa_key_directory` (public schema): maps the sha256 of an analytics app key to its tenant and key
  row, so `POST /api/v0/events` can find the tenant from the `App-Key` header alone (the Aptabase key format
  `A-SH-<random>` has no room for a tenant). Only digests are stored here; the key's state lives in the tenant's
  `pa_app_keys`. Revoked keys are removed. System actor only.
  """
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.ProductAnalytics,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "pa_key_directory"
    repo ReviewRelay.Repo

    references do
      reference :tenant, on_delete: :delete, index?: true
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy always() do
      forbid_if always()
    end
  end

  attributes do
    attribute :key_hash, :string,
      primary_key?: true,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :tenant_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :key_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :tenant, ReviewRelay.Control.Tenant,
      source_attribute: :tenant_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
