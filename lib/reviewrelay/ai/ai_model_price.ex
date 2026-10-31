defmodule ReviewRelay.AI.AIModelPrice do
  @moduledoc "Table `ai_model_prices` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.AI,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "ai_model_prices"
    repo ReviewRelay.Repo

    check_constraints do
      check_constraint :input_per_million_usd, "ai_model_prices_input_per_million_usd_check_0",
        check: "input_per_million_usd>=0",
        message: "is invalid"

      check_constraint :output_per_million_usd, "ai_model_prices_output_per_million_usd_check_1",
        check: "output_per_million_usd>=0",
        message: "is invalid"
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    create :upsert do
      description "Insert or update a model price (also the internal budget configuration row)."
      accept [:model, :input_per_million_usd, :output_per_million_usd]
      upsert? true
      upsert_fields [:input_per_million_usd, :output_per_million_usd, :updated_at]
    end
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      access_type :strict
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
    attribute :model, :string,
      primary_key?: true,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :input_per_million_usd, :float, allow_nil?: false, default: 0.0, public?: true
    attribute :output_per_million_usd, :float, allow_nil?: false, default: 0.0, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end
end
