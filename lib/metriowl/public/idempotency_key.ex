defmodule MetriOwl.Public.IdempotencyKey do
  @moduledoc """
  Table `api_idempotency_keys`: the first answer to a `POST` with `Idempotency-Key` per credential, kept 24 hours
  (`MetriOwl.Public.Idempotency`). A pending row (status 0) is written before the operation runs; the unique index
  on `(credential_id, key_hash)` makes a parallel repeat fail instead of running twice. System actor only.
  """
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Public,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "api_idempotency_keys"
    repo MetriOwl.Repo

    migration_defaults id: "fragment(\"gen_random_uuid()::text\")"

    custom_indexes do
      index ["expires_at"], name: "api_idempotency_keys_expires_idx"
    end

    identity_index_names api_idempotency_keys_unique: "api_idempotency_keys_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass MetriOwl.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy always() do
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

    attribute :credential_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :key_hash, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :request_hash, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :status, :integer, allow_nil?: false, default: 0, public?: true
    attribute :body, :string, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :expires_at, :utc_datetime_usec, allow_nil?: false, public?: true
    create_timestamp :created_at, writable?: true, public?: true
  end

  identities do
    identity :api_idempotency_keys_unique, [:credential_id, :key_hash]
  end
end
