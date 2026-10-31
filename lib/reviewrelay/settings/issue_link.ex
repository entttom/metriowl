defmodule ReviewRelay.Settings.IssueLink do
  @moduledoc "Table `issue_links` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Settings,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "issue_links"
    repo ReviewRelay.Repo

    references do
      reference :integration, on_delete: :delete, index?: false
      reference :review, on_delete: :delete, index?: false
    end

    identity_index_names issue_links_integration_id_external_id_unique: "issue_links_integration_id_external_id_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  # Real rules (Settings area): members read, editors create issues from reviews, admins change or remove links.
  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if ReviewRelay.Policies.Checks.TenantMember
    end

    policy action_type(:create) do
      authorize_if ReviewRelay.Policies.Checks.TenantEditor
    end

    policy action_type([:update, :destroy]) do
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

    attribute :review_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :feature_request_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :known_issue_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :integration_id, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :external_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :external_key, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :external_url, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :state, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :last_synced_at, :utc_datetime_usec, allow_nil?: true, public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :integration, ReviewRelay.Settings.IssueIntegration,
      source_attribute: :integration_id,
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
    identity :issue_links_integration_id_external_id_unique, [:integration_id, :external_id]
  end
end
