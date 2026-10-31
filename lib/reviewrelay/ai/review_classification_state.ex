defmodule ReviewRelay.AI.ReviewClassificationState do
  @moduledoc "Table `review_classification_state` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.AI,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "review_classification_state"
    repo ReviewRelay.Repo
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    create :set do
      description "Sets the auto-classification state of a review (INSERT OR REPLACE)."
      accept [:review_id, :status, :error]
      upsert? true
      upsert_fields [:status, :error, :updated_at]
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
      forbid_if always()
    end
  end

  multitenancy do
    strategy :context
  end

  attributes do
    attribute :review_id, :string,
      primary_key?: true,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :status, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :error, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end
end
