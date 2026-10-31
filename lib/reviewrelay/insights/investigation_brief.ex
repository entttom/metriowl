defmodule ReviewRelay.Insights.InvestigationBrief do
  @moduledoc "Table `investigation_briefs` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Insights,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "investigation_briefs"
    repo ReviewRelay.Repo

    references do
      reference :incident, on_delete: :delete, index?: false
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

    attribute :body_json, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :generated_at, :utc_datetime_usec, allow_nil?: false, public?: true
  end

  relationships do
    belongs_to :incident, ReviewRelay.Intelligence.Incident,
      source_attribute: :incident_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
