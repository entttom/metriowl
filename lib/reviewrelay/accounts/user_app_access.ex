defmodule ReviewRelay.Accounts.UserAppAccess do
  @moduledoc "Table `user_app_access` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Accounts,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "user_app_access"
    repo ReviewRelay.Repo

    references do
      reference :app, on_delete: :delete, index?: false
      reference :user, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["user_id"], name: "user_app_access_user_idx"
    end

    identity_index_names user_app_access_unique: "user_app_access_unique"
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
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
      authorize_if expr(user_id == ^actor(:user_id))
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

    attribute :user_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :app_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :app, ReviewRelay.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :user, ReviewRelay.Accounts.User,
      source_attribute: :user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :user_app_access_unique, [:user_id, :app_id]
  end
end
