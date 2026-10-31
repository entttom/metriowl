defmodule ReviewRelay.Public.ReviewTelemetryCorrelation do
  @moduledoc "Table `review_telemetry_correlations` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Public,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "review_telemetry_correlations"
    repo ReviewRelay.Repo

    references do
      reference :telemetry_signal, on_delete: :delete, index?: false
      reference :review, on_delete: :delete, index?: false
    end

    identity_index_names review_telemetry_correlations_review_id_telemetry_:
                           "review_telemetry_correlations_review_id_telemetry_si_a75dd9_uq"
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
      authorize_if {ReviewRelay.Public.Checks.RelatedAppAccessible, path: [:review]}
    end

    # Written only by the public endpoints, the worker and the ingest/sync code (system actor).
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

    attribute :review_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :telemetry_signal_id, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :score, :float, allow_nil?: false, public?: true
    attribute :reason, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :telemetry_signal, ReviewRelay.Public.TelemetrySignal,
      source_attribute: :telemetry_signal_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :review, ReviewRelay.Reviews.Review,
      source_attribute: :review_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :review_telemetry_correlations_review_id_telemetry_, [:review_id, :telemetry_signal_id]
  end
end
