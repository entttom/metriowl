defmodule Revadra.Settings.RestoreDrill do
  @moduledoc "Table `restore_drills` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :revadra,
    domain: Revadra.Settings,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "restore_drills"
    repo Revadra.Repo

    check_constraints do
      check_constraint :status, "restore_drills_status_check_0",
        check: "status IN('running','passed','failed')",
        message: "is invalid"
    end

    custom_indexes do
      index ["checked_at DESC"], name: "restore_drills_checked_idx"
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
    attribute :id, :string,
      primary_key?: true,
      allow_nil?: false,
      default: &Ash.UUID.generate/0,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :backup_label, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :status, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :quick_check, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :schema_version, :integer, allow_nil?: true, public?: true
    attribute :error, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :checked_at, :utc_datetime_usec, allow_nil?: false, public?: true
  end
end
