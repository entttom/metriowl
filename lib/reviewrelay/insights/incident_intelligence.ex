defmodule ReviewRelay.Insights.IncidentIntelligence do
  @moduledoc "Table `incident_intelligence` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Insights,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "incident_intelligence"
    repo ReviewRelay.Repo

    references do
      reference :regression_of_known_issue, on_delete: :nilify, index?: false
      reference :incident, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :confidence_score, "incident_intelligence_confidence_score_check_0",
        check: "confidence_score BETWEEN 0 AND 100",
        message: "is invalid"

      check_constraint :canary_score, "incident_intelligence_canary_score_check_1",
        check: "canary_score BETWEEN 0 AND 100",
        message: "is invalid"
    end

    custom_indexes do
      index ["confidence_score DESC", "updated_at DESC"], name: "incident_intelligence_confidence_idx"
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
      authorize_if {ReviewRelay.Insights.Checks.AccessibleApp, path: [:incident]}
    end

    policy action_type([:create, :update, :destroy]) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end
  end

  multitenancy do
    strategy :context
  end

  attributes do
    attribute :incident_id, :string,
      primary_key?: true,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :root_cause_hypothesis, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :confidence_score, :integer, allow_nil?: false, default: 0, public?: true
    attribute :first_signal_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :time_to_signal_minutes, :integer, allow_nil?: true, public?: true

    attribute :regression_of_known_issue_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :canary_score, :integer, allow_nil?: false, default: 0, public?: true

    attribute :suggested_actions_json, :string,
      allow_nil?: false,
      default: "[]",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :regression_of_known_issue, ReviewRelay.Intelligence.KnownIssue,
      source_attribute: :regression_of_known_issue_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :incident, ReviewRelay.Intelligence.Incident,
      source_attribute: :incident_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
