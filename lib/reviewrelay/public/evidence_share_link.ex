defmodule ReviewRelay.Public.EvidenceShareLink do
  @moduledoc "Table `evidence_share_links` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Public,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "evidence_share_links"
    repo ReviewRelay.Repo

    references do
      reference :created_by_user, on_delete: :nilify, index?: false
      reference :evidence_pack, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["evidence_pack_id", "revoked_at", "expires_at"], name: "evidence_share_links_pack_idx"
    end

    identity_index_names evidence_share_links_token_hash_unique: "evidence_share_links_token_hash_unique"
  end

  field_policies do
    # Security review finding 10: secret columns only for the system actor and tenant admins.
    field_policy [:token_hash, :password_salt, :password_hash] do
      authorize_if ReviewRelay.Policies.Checks.SystemActor
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end

    field_policy :* do
      authorize_if always()
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    # Share links are created and revoked from the admin-only analyst/evidence page; resolving a public link runs
    # as the system actor.
    policy always() do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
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

    attribute :evidence_pack_id, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :token_hash, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :password_salt, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :password_hash, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :expires_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :revoked_at, :utc_datetime_usec, allow_nil?: true, public?: true

    attribute :created_by_user_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    create_timestamp :created_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :created_by_user, ReviewRelay.Accounts.User,
      source_attribute: :created_by_user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :evidence_pack, ReviewRelay.Intelligence.EvidencePack,
      source_attribute: :evidence_pack_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :evidence_share_links_token_hash_unique, [:token_hash]
  end
end
