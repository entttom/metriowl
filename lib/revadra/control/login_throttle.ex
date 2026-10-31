defmodule Revadra.Control.LoginThrottle do
  @moduledoc "Table `login_throttles` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :revadra,
    domain: Revadra.Control,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "login_throttles"
    repo Revadra.Repo

    custom_indexes do
      index ["updated_at"], name: "login_throttles_updated_idx"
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
