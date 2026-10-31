defmodule Revadra.Public.PublicRateLimit do
  @moduledoc "Table `public_rate_limits` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :revadra,
    domain: Revadra.Public,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "public_rate_limits"
    repo Revadra.Repo

    check_constraints do
      check_constraint :attempts, "public_rate_limits_attempts_check_0", check: "attempts>=0", message: "is invalid"
    end

    custom_indexes do
      index ["locked_until", "updated_at"], name: "public_rate_limits_locked_idx"
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass Revadra.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if Revadra.Policies.Checks.TenantMember
    end

    policy action_type([:create, :update, :destroy]) do
      authorize_if Revadra.Policies.Checks.TenantAdmin
    end
  end

  multitenancy do
    strategy :context
  end

  attributes do
    attribute :rate_key, :string,
      primary_key?: true,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :attempts, :integer, allow_nil?: false, default: 0, public?: true
    attribute :window_started_at, :utc_datetime_usec, allow_nil?: false, public?: true
    attribute :locked_until, :utc_datetime_usec, allow_nil?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end
end
