defmodule ReviewRelay.Control.ServerWebauthnChallenge do
  @moduledoc "Table `server_webauthn_challenges` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Control,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "server_webauthn_challenges"
    repo ReviewRelay.Repo

    references do
      reference :server_admin, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :purpose, "server_webauthn_challenges_purpose_check_0",
        check: "purpose IN ('register','authenticate')",
        message: "is invalid"
    end

    custom_indexes do
      index ["server_admin_id", "purpose", "expires_at"], name: "server_webauthn_challenges_admin_idx"
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    # Security state: written and read only by the auth domain code (system actor), never by a user or admin directly.
    policy always() do
      forbid_if always()
    end
  end

  attributes do
    attribute :id, :string,
      primary_key?: true,
      allow_nil?: false,
      default: &Ash.UUID.generate/0,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :server_admin_id, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :challenge, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :purpose, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :expires_at, :utc_datetime_usec, allow_nil?: false, public?: true
    create_timestamp :created_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :server_admin, ReviewRelay.Control.ServerAdmin,
      source_attribute: :server_admin_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
