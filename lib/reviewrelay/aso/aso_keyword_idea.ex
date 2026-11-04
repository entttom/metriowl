defmodule ReviewRelay.ASO.AsoKeywordIdea do
  @moduledoc "Table `aso_keyword_ideas`. Keyword ideas extracted from reviews (evidence-bound suggestions, never search volumes or rankings)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.ASO,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "aso_keyword_ideas"
    repo ReviewRelay.Repo

    references do
      reference :app, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["app_id", "status"], name: "aso_keyword_ideas_app_status_idx"
    end

    migration_types rating_avg: {:decimal, 18, 4}

    identity_index_names aso_keyword_ideas_unique: "aso_keyword_ideas_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    create :upsert do
      description "Idempotent write: inserts the row or updates the existing one with the same natural key."
      accept :*
      upsert? true
      upsert_identity :aso_keyword_ideas_unique
      upsert_fields [:category, :mentions, :rating_avg, :evidence_json, :generated_at, :updated_at]
    end

    update :set_status do
      description "Accept or dismiss a keyword idea (editors and admins)."
      accept [:status]
    end
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      forbid_unless ReviewRelay.Policies.Checks.TenantMember
      authorize_if {ReviewRelay.Policies.Checks.AccessibleApp, attribute: :app_id}
    end

    policy action(:set_status) do
      forbid_unless ReviewRelay.Policies.Checks.TenantEditor
      authorize_if {ReviewRelay.Policies.Checks.AccessibleApp, attribute: :app_id}
    end

    policy action_type([:create, :destroy]) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end

    policy action(:update) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end
  end

  validations do
    validate one_of(:category, ["existing_feature", "use_case", "strength", "descriptive", "requested_feature"])
    validate one_of(:status, ["suggested", "accepted", "dismissed"])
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
    attribute :locale, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :term, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :category, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :mentions, :integer, allow_nil?: false, default: 0, public?: true
    attribute :rating_avg, ReviewRelay.Sales.Types.Amount, allow_nil?: true, public?: true

    attribute :evidence_json, :string,
      allow_nil?: false,
      default: "[]",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :status, :string,
      allow_nil?: false,
      default: "suggested",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :generated_at, :utc_datetime_usec, allow_nil?: false, default: &DateTime.utc_now/0, public?: true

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

  identities do
    identity :aso_keyword_ideas_unique, [:app_id, :locale, :term]
  end
end
