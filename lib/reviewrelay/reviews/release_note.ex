defmodule ReviewRelay.Reviews.ReleaseNote do
  @moduledoc "Table `release_notes` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Reviews,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "release_notes"
    repo ReviewRelay.Repo

    references do
      reference :app, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :source, "release_notes_source_check_0",
        check: "source IN('app_store','google_play')",
        message: "is invalid"
    end

    custom_indexes do
      index ["app_id", "source", "released_at DESC"], name: "release_notes_app_idx"
    end

    identity_index_names release_notes_unique: "release_notes_unique"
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
      authorize_if {ReviewRelay.Policies.Checks.AccessibleApp, attribute: :app_id}
    end

    policy action_type([:create, :update, :destroy]) do
      forbid_unless ReviewRelay.Policies.Checks.TenantAdmin
      authorize_if {ReviewRelay.Policies.Checks.AccessibleApp, attribute: :app_id}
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
    attribute :source, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :platform, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :version, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :version_code, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :locale, :string,
      allow_nil?: false,
      default: "default",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :notes, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :released_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :synced_at, :utc_datetime_usec, allow_nil?: false, public?: true
  end

  relationships do
    belongs_to :app, ReviewRelay.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :release_notes_unique, [:app_id, :source, :version, :locale]
  end
end
