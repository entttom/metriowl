defmodule ReviewRelay.Reviews.ReviewDelivery do
  @moduledoc "Table `review_deliveries` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Reviews,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "review_deliveries"
    repo ReviewRelay.Repo

    references do
      reference :target, on_delete: :restrict, index?: false
      reference :review, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["telegram_chat_id", "telegram_message_id"], name: "review_deliveries_message_idx"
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
    attribute :target_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :telegram_message_id, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :telegram_chat_id, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    create_timestamp :created_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :target, ReviewRelay.Notifications.TelegramTarget,
      source_attribute: :target_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :review, ReviewRelay.Reviews.Review,
      source_attribute: :review_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
