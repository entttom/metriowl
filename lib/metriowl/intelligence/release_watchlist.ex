defmodule MetriOwl.Intelligence.ReleaseWatchlist do
  @moduledoc "Table `release_watchlists` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Intelligence,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "release_watchlists"
    repo MetriOwl.Repo

    references do
      reference :app, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :severity, "release_watchlists_severity_check_0",
        check: "severity IN('info','warning','critical')",
        message: "is invalid"
    end

    custom_indexes do
      index ["app_id", "active", "version"], name: "release_watchlists_app_idx"
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass MetriOwl.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      forbid_unless MetriOwl.Policies.Checks.TenantMember
      authorize_if MetriOwl.Intelligence.Checks.AppAccess
    end

    policy action_type([:create, :update, :destroy]) do
      authorize_if MetriOwl.Policies.Checks.TenantAdmin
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
    attribute :version, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :topic, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :keywords_json, :string,
      allow_nil?: false,
      default: "[]",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :severity, :string,
      allow_nil?: false,
      default: "warning",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :active, :boolean, allow_nil?: false, default: true, public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :app, MetriOwl.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
