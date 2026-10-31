defmodule ReviewRelay.Accounts.OidcState do
  @moduledoc "Table `oidc_states` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Accounts,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "oidc_states"
    repo ReviewRelay.Repo

    custom_indexes do
      index ["expires_at"], name: "oidc_states_expiry_idx"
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

    attribute :nonce, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :code_verifier, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :redirect_uri, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :expires_at, :utc_datetime_usec, allow_nil?: false, public?: true
    create_timestamp :created_at, writable?: true, public?: true
  end
end
