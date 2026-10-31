defmodule ReviewRelay.Intelligence.PolicyGuardrail do
  @moduledoc "Table `policy_guardrails` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Intelligence,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "policy_guardrails"
    repo ReviewRelay.Repo

    references do
      reference :app, on_delete: :delete, index?: false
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
    attribute :app_id, :string,
      primary_key?: true,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :medical_claims, :boolean, allow_nil?: false, default: false, public?: true
    attribute :refund_promises, :boolean, allow_nil?: false, default: true, public?: true
    attribute :guarantee_promises, :boolean, allow_nil?: false, default: true, public?: true
    attribute :liability_admissions, :boolean, allow_nil?: false, default: true, public?: true
    attribute :pii_publication, :boolean, allow_nil?: false, default: true, public?: true
    attribute :custom_rules, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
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
