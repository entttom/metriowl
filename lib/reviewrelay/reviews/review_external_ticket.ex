defmodule ReviewRelay.Reviews.ReviewExternalTicket do
  @moduledoc "Table `review_external_tickets` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Reviews,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "review_external_tickets"
    repo ReviewRelay.Repo

    references do
      reference :integration, on_delete: :delete, index?: false
      reference :review, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["integration_id", "last_synced_at"], name: "review_external_tickets_sync_idx"
    end

    identity_index_names review_external_tickets_unique: "review_external_tickets_unique"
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
      authorize_if ReviewRelay.Reviews.Checks.AccessibleReview
    end

    # Creating rows is only possible through the Reviews domain functions, which check the review's app first.
    policy action_type(:create) do
      authorize_if ReviewRelay.Policies.Checks.TenantEditor
    end

    policy action_type([:update, :destroy]) do
      forbid_unless ReviewRelay.Policies.Checks.TenantEditor
      authorize_if ReviewRelay.Reviews.Checks.AccessibleReview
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

    attribute :integration_id, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :external_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :external_url, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :state, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :last_synced_at, :utc_datetime_usec, allow_nil?: true, public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :integration, ReviewRelay.Settings.SupportIntegration,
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
    identity :review_external_tickets_unique, [:review_id, :integration_id, :external_id]
  end
end
