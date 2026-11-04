defmodule ReviewRelay.ASO.AsoSuggestion do
  @moduledoc "Table `aso_suggestions`. Proposed listing texts (AI or rule based). Always a suggestion; `accepted` means the user applies it manually in the store."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.ASO,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "aso_suggestions"
    repo ReviewRelay.Repo

    references do
      reference :app, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["app_id", "status"], name: "aso_suggestions_app_status_idx"
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    update :decide do
      description "Accept or dismiss a suggestion (editors and admins); records who decided and when."
      accept [:status]
      change set_attribute(:decided_by, expr(^actor(:user_id)))
      change set_attribute(:decided_at, &DateTime.utc_now/0)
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

    policy action(:decide) do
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
    validate one_of(:store, ["apple", "google_play"])
    validate one_of(:kind, ["ai", "rule"])
    validate one_of(:status, ["proposed", "accepted", "dismissed"])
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
    attribute :store, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :locale, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :field, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :kind, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :current_text, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :suggested_text, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :rationale, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :checks_json, :string,
      allow_nil?: false,
      default: "{}",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :status, :string,
      allow_nil?: false,
      default: "proposed",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :model, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :listing_hash, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :requested_by, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :decided_by, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :decided_at, :utc_datetime_usec, allow_nil?: true, public?: true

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
