defmodule ReviewRelay.Control.LoginThrottle do
  @moduledoc "Table `login_throttles` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Control,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "login_throttles"
    repo ReviewRelay.Repo

    custom_indexes do
      index ["updated_at"], name: "login_throttles_updated_idx"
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
    attribute :key_hash, :string,
      primary_key?: true,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :failures, :integer, allow_nil?: false, default: 0, public?: true
    attribute :window_started_at, :utc_datetime_usec, allow_nil?: false, public?: true
    attribute :blocked_until, :utc_datetime_usec, allow_nil?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end
end
