defmodule ReviewRelay.Intelligence.OutageMode do
  @moduledoc "Table `outage_modes` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Intelligence,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "outage_modes"
    repo ReviewRelay.Repo

    references do
      reference :created_by_user, on_delete: :nilify, index?: false
      reference :incident, on_delete: :nilify, index?: false
      reference :app, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :status, "outage_modes_status_check_0",
        check: "status IN('active','ended')",
        message: "is invalid"

      check_constraint :sla_hours, "outage_modes_sla_hours_check_1",
        check: "sla_hours BETWEEN 1 AND 72",
        message: "is invalid"
    end

    custom_indexes do
      index ["app_id"], name: "outage_modes_one_active", unique: true, where: "status='active'"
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
    attribute :incident_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :title, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :guidance, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :status, :string,
      allow_nil?: false,
      default: "active",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :sla_hours, :integer, allow_nil?: false, default: 1, public?: true
    attribute :started_at, :utc_datetime_usec, allow_nil?: false, public?: true
    attribute :ended_at, :utc_datetime_usec, allow_nil?: true, public?: true

    attribute :created_by_user_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true
  end

  relationships do
    belongs_to :created_by_user, ReviewRelay.Accounts.User,
      source_attribute: :created_by_user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :incident, ReviewRelay.Intelligence.Incident,
      source_attribute: :incident_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :app, ReviewRelay.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
