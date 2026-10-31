defmodule Revadra.Reviews.InboxAction do
  @moduledoc "Table `inbox_actions` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :revadra,
    domain: Revadra.Reviews,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "inbox_actions"
    repo Revadra.Repo

    references do
      reference :user, on_delete: :delete, index?: false
      reference :review, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["user_id", "created_at DESC"], name: "inbox_actions_user_idx"
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass Revadra.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if Revadra.Policies.Checks.TenantMember
    end

    policy action_type([:create, :update, :destroy]) do
      authorize_if Revadra.Policies.Checks.TenantAdmin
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
    attribute :user_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :action, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :user, Revadra.Accounts.User,
      source_attribute: :user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :review, Revadra.Reviews.Review,
      source_attribute: :review_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
