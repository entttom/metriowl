defmodule ReviewRelay.Insights.CrossAppSignal do
  @moduledoc "Table `cross_app_signals` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Insights,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "cross_app_signals"
    repo ReviewRelay.Repo

    check_constraints do
      check_constraint :confidence_score, "cross_app_signals_confidence_score_check_0",
        check: "confidence_score BETWEEN 0 AND 100",
        message: "is invalid"

      check_constraint :review_count, "cross_app_signals_review_count_check_1",
        check: "review_count>=0",
        message: "is invalid"

      check_constraint :status, "cross_app_signals_status_check_2",
        check: "status IN('open','monitoring','resolved')",
        message: "is invalid"
    end

    custom_indexes do
      index ["status", "confidence_score DESC", "updated_at DESC"], name: "cross_app_signals_status_idx"
    end

    identity_index_names cross_app_signals_signal_key_unique: "cross_app_signals_signal_key_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if ReviewRelay.Policies.Checks.TenantMember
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

    attribute :signal_key, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :title, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :summary, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :confidence_score, :integer, allow_nil?: false, default: 0, public?: true

    attribute :app_ids_json, :string,
      allow_nil?: false,
      default: "[]",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :review_count, :integer, allow_nil?: false, default: 0, public?: true

    attribute :status, :string,
      allow_nil?: false,
      default: "open",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  identities do
    identity :cross_app_signals_signal_key_unique, [:signal_key]
  end
end
