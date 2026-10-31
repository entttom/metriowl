defmodule ReviewRelay.Intelligence.FollowupCampaignReview do
  @moduledoc "Table `followup_campaign_reviews` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Intelligence,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "followup_campaign_reviews"
    repo ReviewRelay.Repo

    references do
      reference :draft, on_delete: :nilify, index?: false
      reference :review, on_delete: :delete, index?: false
      reference :campaign, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :status, "followup_campaign_reviews_status_check_0",
        check: "status IN('pending','draft_ready','failed','skipped')",
        message: "is invalid"
    end

    custom_indexes do
      index ["campaign_id", "status", "updated_at"], name: "followup_campaign_reviews_status_idx"
    end

    identity_index_names followup_campaign_reviews_unique: "followup_campaign_reviews_unique"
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
      authorize_if {ReviewRelay.Intelligence.Checks.AppAccess, path: [:campaign]}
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

    attribute :campaign_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :review_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :draft_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :status, :string,
      allow_nil?: false,
      default: "pending",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :error, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :draft, ReviewRelay.Reviews.ReviewDraft,
      source_attribute: :draft_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :review, ReviewRelay.Reviews.Review,
      source_attribute: :review_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :campaign, ReviewRelay.Intelligence.FollowupCampaign,
      source_attribute: :campaign_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :followup_campaign_reviews_unique, [:campaign_id, :review_id]
  end
end
