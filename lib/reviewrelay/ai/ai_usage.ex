defmodule ReviewRelay.AI.AIUsage do
  @moduledoc "Table `ai_usage` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.AI,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "ai_usage"
    repo ReviewRelay.Repo

    references do
      reference :review, on_delete: :nilify, index?: false
      reference :app, on_delete: :nilify, index?: false
      reference :user, on_delete: :nilify, index?: false
    end

    check_constraints do
      check_constraint :input_tokens, "ai_usage_input_tokens_check_0", check: "input_tokens>=0", message: "is invalid"

      check_constraint :output_tokens, "ai_usage_output_tokens_check_1",
        check: "output_tokens>=0",
        message: "is invalid"

      check_constraint :total_tokens, "ai_usage_total_tokens_check_2", check: "total_tokens>=0", message: "is invalid"

      check_constraint :estimated_cost_usd, "ai_usage_estimated_cost_usd_check_3",
        check: "estimated_cost_usd>=0",
        message: "is invalid"
    end

    custom_indexes do
      index ["user_id", "created_at DESC"], name: "ai_usage_user_idx"
      index ["created_at DESC", "app_id", "operation"], name: "ai_usage_created_idx"
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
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
      forbid_if always()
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

    attribute :user_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :app_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :review_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :operation, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :model, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :input_tokens, :integer, allow_nil?: false, default: 0, public?: true
    attribute :output_tokens, :integer, allow_nil?: false, default: 0, public?: true
    attribute :total_tokens, :integer, allow_nil?: false, default: 0, public?: true
    attribute :estimated_cost_usd, :float, allow_nil?: false, default: 0.0, public?: true
    create_timestamp :created_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :review, ReviewRelay.Reviews.Review,
      source_attribute: :review_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :app, ReviewRelay.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :user, ReviewRelay.Accounts.User,
      source_attribute: :user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
