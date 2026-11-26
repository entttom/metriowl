defmodule ReviewRelay.Sales.SalesGoal do
  @moduledoc """
  Table `sales_goals`: the team's monthly earnings goal (`ReviewRelay.Sales.Goals`), in total (`app_id` `nil`) or per
  app. A row is valid from its `month` (`YYYY-MM`) until a later row of the same app replaces it, so past months keep
  the goal they had. Financial data: read by financial actors, written by admins (audited as `sales.goal_updated`).
  """
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Sales,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "sales_goals"
    repo ReviewRelay.Repo

    references do
      reference :app, on_delete: :delete, index?: false
    end

    migration_types amount: {:decimal, 18, 4}

    identity_index_names sales_goals_unique: "sales_goals_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      forbid_unless ReviewRelay.Policies.Checks.TenantMember
      forbid_unless ReviewRelay.Sales.Checks.Financial
      authorize_if {ReviewRelay.Policies.Checks.AccessibleApp, attribute: :app_id, allow_nil: true}
    end

    policy action_type([:create, :update, :destroy]) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end
  end

  validations do
    validate match(:month, ~r/^\d{4}-(0[1-9]|1[0-2])$/)
    validate match(:currency, ~r/^[A-Z]{3}$/)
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

    attribute :app_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :month, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :amount, ReviewRelay.Sales.Types.Amount, allow_nil?: true, public?: true
    attribute :currency, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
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
    identity :sales_goals_unique, [:app_id, :month], nils_distinct?: false
  end
end
