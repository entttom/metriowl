defmodule ReviewRelay.Control.SecurityStepUpWindow do
  @moduledoc "Table `security_step_up_windows` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Control,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "security_step_up_windows"
    repo ReviewRelay.Repo

    custom_indexes do
      index ["elevated_until"], name: "security_step_up_windows_until_idx"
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
    attribute :jti_hash, :string,
      primary_key?: true,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :account, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :elevated_until, :utc_datetime_usec, allow_nil?: false, public?: true
  end
end
