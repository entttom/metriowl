defmodule ReviewRelay.Accounts.WebauthnCredential do
  @moduledoc "Table `webauthn_credentials` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Accounts,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "webauthn_credentials"
    repo ReviewRelay.Repo

    references do
      reference :user, on_delete: :delete, index?: false
    end

    identity_index_names webauthn_credentials_credential_id_unique: "webauthn_credentials_credential_id_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      forbid_unless ReviewRelay.Policies.Checks.TenantMember
      authorize_if expr(user_id == ^actor(:user_id))
    end

    policy action_type(:destroy) do
      forbid_unless ReviewRelay.Policies.Checks.TenantMember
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
    attribute :credential_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :public_key, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :counter, :integer, allow_nil?: false, default: 0, public?: true
    attribute :transports, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :device_name, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
    attribute :last_used_at, :utc_datetime_usec, allow_nil?: true, public?: true
  end

  relationships do
    belongs_to :user, ReviewRelay.Accounts.User,
      source_attribute: :user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :webauthn_credentials_credential_id_unique, [:credential_id]
  end
end
