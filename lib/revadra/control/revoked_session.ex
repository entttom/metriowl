defmodule Revadra.Control.RevokedSession do
  @moduledoc "Table `revoked_sessions` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :revadra,
    domain: Revadra.Control,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "revoked_sessions"
    repo Revadra.Repo

    custom_indexes do
      index ["expires_at"], name: "revoked_sessions_expires_idx"
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass Revadra.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy always() do
      authorize_if Revadra.Policies.Checks.ServerAdmin
    end
  end

  attributes do
    attribute :jti_hash, :string,
      primary_key?: true,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :expires_at, :utc_datetime_usec, allow_nil?: false, public?: true
  end
end
