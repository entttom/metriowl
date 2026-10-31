defmodule ReviewRelay.Settings.ReleaseGate do
  @moduledoc "Table `release_gates` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Settings,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "release_gates"
    repo ReviewRelay.Repo

    references do
      reference :app, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :state, "release_gates_state_check_0",
        check: "state IN ('clear','warning','hold','acknowledged')",
        message: "is invalid"
    end

    identity_index_names release_gates_app_id_app_version_unique: "release_gates_app_id_app_version_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  # Real rules (Settings area): members read the rows of the apps they may access, admins change them.
  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      forbid_unless ReviewRelay.Policies.Checks.TenantMember
      authorize_if {ReviewRelay.Policies.Checks.AccessibleApp, attribute: :app_id}
    end

    policy action_type([:create, :update, :destroy]) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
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

    attribute :app_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :app_version, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :state, :string,
      allow_nil?: false,
      default: "clear",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :score, :float, allow_nil?: false, default: 0.0, public?: true
    attribute :reason, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :evidence_json, :string,
      allow_nil?: false,
      default: "{}",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :first_seen_at, :utc_datetime_usec, allow_nil?: false, public?: true
    attribute :acknowledged_score, :float, allow_nil?: true, public?: true
    attribute :acknowledged_at, :utc_datetime_usec, allow_nil?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :app, ReviewRelay.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :release_gates_app_id_app_version_unique, [:app_id, :app_version]
  end
end
