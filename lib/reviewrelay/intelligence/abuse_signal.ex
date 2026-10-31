defmodule ReviewRelay.Intelligence.AbuseSignal do
  @moduledoc "Table `abuse_signals` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Intelligence,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "abuse_signals"
    repo ReviewRelay.Repo

    references do
      reference :app, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :state, "abuse_signals_state_check_0",
        check: "state IN ('open','acknowledged','dismissed')",
        message: "is invalid"
    end

    custom_indexes do
      index ["app_id", "created_at DESC"], name: "abuse_signals_app_idx"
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
      forbid_unless ReviewRelay.Policies.Checks.TenantMember
      authorize_if ReviewRelay.Intelligence.Checks.AppAccess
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
    attribute :window_start, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :window_end, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :signal_type, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :score, :float, allow_nil?: false, public?: true
    attribute :severity, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :summary, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :evidence_json, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :state, :string,
      allow_nil?: false,
      default: "open",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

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
end
