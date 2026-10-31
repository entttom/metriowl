defmodule ReviewRelay.Public.SupportHandoff do
  @moduledoc "Table `support_handoffs` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Public,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "support_handoffs"
    repo ReviewRelay.Repo

    references do
      reference :created_by_user, on_delete: :nilify, index?: false
      reference :review, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :state, "support_handoffs_state_check_0",
        check: "state IN ('open','submitted','closed','expired')",
        message: "is invalid"
    end

    custom_indexes do
      index ["review_id", "created_at DESC"], name: "support_handoffs_review_idx"
    end

    identity_index_names support_handoffs_display_code_unique: "support_handoffs_display_code_unique",
                         support_handoffs_public_token_hash_unique: "support_handoffs_public_token_hash_unique"
  end

  field_policies do
    # Security review finding 10: secret columns only for the system actor and tenant admins.
    field_policy [:public_token_hash] do
      authorize_if ReviewRelay.Policies.Checks.SystemActor
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end

    field_policy :* do
      authorize_if always()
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
      authorize_if {ReviewRelay.Public.Checks.RelatedAppAccessible, path: [:review]}
    end

    # Editors and admins create hand-off links for reviews of apps they can access (canEditReviews + userCanAccessApp).
    policy action_type(:create) do
      forbid_unless ReviewRelay.Policies.Checks.TenantEditor
      authorize_if ReviewRelay.Public.Checks.ReviewAccessible
    end

    # State changes (submitted/expired) come from the public submission and lazy expiry (system actor).
    policy action_type([:update, :destroy]) do
      forbid_if always()
    end

    # Security review finding 10: rows created by a user are attributed to that user only.
    policy action_type(:create) do
      authorize_if {ReviewRelay.Policies.Checks.OwnRowOnCreate, attribute: :created_by_user_id}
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

    attribute :public_token_hash, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :display_code, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :expires_at, :utc_datetime_usec, allow_nil?: false, public?: true

    attribute :state, :string,
      allow_nil?: false,
      default: "open",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :created_by_user_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :created_by_user, ReviewRelay.Accounts.User,
      source_attribute: :created_by_user_id,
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
    identity :support_handoffs_display_code_unique, [:display_code]
    identity :support_handoffs_public_token_hash_unique, [:public_token_hash]
  end
end
