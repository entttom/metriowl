defmodule ReviewRelay.Insights.PhraseTrend do
  @moduledoc "Table `phrase_trends` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Insights,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "phrase_trends"
    repo ReviewRelay.Repo

    references do
      reference :app, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :count, "phrase_trends_count_check_0", check: "count>=0", message: "is invalid"

      check_constraint :previous_count, "phrase_trends_previous_count_check_1",
        check: "previous_count>=0",
        message: "is invalid"
    end

    custom_indexes do
      index ["app_id", "delta DESC", "count DESC"], name: "phrase_trends_hot_idx"
    end

    identity_index_names phrase_trends_unique: "phrase_trends_unique"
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
      authorize_if {ReviewRelay.Insights.Checks.AccessibleApp, []}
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
    attribute :phrase, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :period_start, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :period_end, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :count, :integer, allow_nil?: false, default: 0, public?: true
    attribute :previous_count, :integer, allow_nil?: false, default: 0, public?: true
    attribute :delta, :integer, allow_nil?: false, default: 0, public?: true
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
    identity :phrase_trends_unique, [:app_id, :phrase, :period_start, :period_end]
  end
end
