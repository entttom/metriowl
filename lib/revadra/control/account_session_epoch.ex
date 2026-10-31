defmodule Revadra.Control.AccountSessionEpoch do
  @moduledoc "Table `account_session_epoch` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :revadra,
    domain: Revadra.Control,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "account_session_epoch"
    repo Revadra.Repo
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
    attribute :account_key, :string,
      primary_key?: true,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :not_before, :utc_datetime_usec, allow_nil?: false, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end
end
