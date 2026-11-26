defmodule MetriOwl.Control.RevokedSession do
  @moduledoc "Table `revoked_sessions` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Control,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "revoked_sessions"
    repo MetriOwl.Repo

    custom_indexes do
      index ["expires_at"], name: "revoked_sessions_expires_idx"
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass MetriOwl.Policies.Checks.SystemActor do
      authorize_if always()
    end

    # Security state: written and read only by the auth domain code (system actor), never by a user or admin directly.
    policy always() do
      forbid_if always()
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
