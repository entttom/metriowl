defmodule ReviewRelay.Intelligence.FeedbackItem do
  @moduledoc "Table `feedback_items` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Intelligence,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "feedback_items"
    repo ReviewRelay.Repo

    references do
      reference :app, on_delete: :delete, index?: false
      reference :source, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :rating, "feedback_items_rating_check_0",
        check: "rating IS NULL OR rating BETWEEN 1 AND 5",
        message: "is invalid"

      check_constraint :status, "feedback_items_status_check_1",
        check: "status IN('new','triaged','linked','resolved','ignored')",
        message: "is invalid"
    end

    custom_indexes do
      index ["source_id", "updated_at"],
        name: "feedback_items_comment_backfill_idx",
        where: "(metadata_json LIKE '%\"comments_omitted\":true%' OR metadata_json LIKE '%\"comments_omitted\":1%')"

      index ["status", "app_id", "created_at DESC"], name: "feedback_items_status_idx"
    end

    identity_index_names feedback_items_unique: "feedback_items_unique"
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
      authorize_if {ReviewRelay.Intelligence.Checks.AppAccess, allow_nil: false}
    end

    policy action_type([:create, :update]) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
      forbid_unless ReviewRelay.Policies.Checks.TenantEditor
      authorize_if {ReviewRelay.Intelligence.Checks.ChangesetApp, attribute: :app_id}
    end

    policy action_type([:destroy]) do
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

    attribute :source_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :app_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :external_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :title, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :body, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :rating, :integer, allow_nil?: true, public?: true
    attribute :author, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :version, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :status, :string,
      allow_nil?: false,
      default: "new",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :metadata_json, :string,
      allow_nil?: false,
      default: "{}",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :source_created_at, :utc_datetime_usec, allow_nil?: true, public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :app, ReviewRelay.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :source, ReviewRelay.Intelligence.FeedbackSource,
      source_attribute: :source_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :feedback_items_unique, [:source_id, :external_id]
  end
end
