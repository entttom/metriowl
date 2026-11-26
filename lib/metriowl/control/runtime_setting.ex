defmodule MetriOwl.Control.RuntimeSetting do
  @moduledoc "Table `runtime_settings` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Control,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "runtime_settings"
    repo MetriOwl.Repo

    check_constraints do
      check_constraint :id, "runtime_settings_id_check_0", check: "id=1", message: "is invalid"
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass MetriOwl.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy always() do
      authorize_if MetriOwl.Policies.Checks.ServerAdmin
    end
  end

  attributes do
    attribute :id, :integer, primary_key?: true, allow_nil?: false, default: 1, public?: true
    attribute :poll_interval_seconds, :integer, allow_nil?: false, default: 300, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end
end
