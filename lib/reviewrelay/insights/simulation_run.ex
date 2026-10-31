defmodule ReviewRelay.Insights.SimulationRun do
  @moduledoc "Table `simulation_runs` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Insights,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "simulation_runs"
    repo ReviewRelay.Repo

    references do
      reference :created_by_user, on_delete: :nilify, index?: false
      reference :app, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :simulation_type, "simulation_runs_simulation_type_check_0",
        check: "simulation_type IN('policy','what_if')",
        message: "is invalid"
    end

    custom_indexes do
      index ["simulation_type", "created_at DESC"], name: "simulation_runs_created_idx"
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    create :record do
      description "Stores a policy or SLA what-if simulation (admins only)."
      accept [:simulation_type, :app_id, :config_json, :result_json, :created_by_user_id]
    end
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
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

    attribute :simulation_type, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :app_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :config_json, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :result_json, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :created_by_user_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    create_timestamp :created_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :created_by_user, ReviewRelay.Accounts.User,
      source_attribute: :created_by_user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :app, ReviewRelay.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
