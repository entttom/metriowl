defmodule ReviewRelay.Sales.SalesPreference do
  @moduledoc """
  Table `sales_preferences`: the target currency of converted amounts (`ReviewRelay.Sales.Preferences`).

  * `user_id` `nil`: the team default, set by admins (audited as `sales.target_currency_updated`).
  * `user_id` set: a personal choice that overrides the team default; only its owner reads and changes it.
  """
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Sales,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "sales_preferences"
    repo ReviewRelay.Repo

    references do
      reference :user, on_delete: :delete, index?: false
    end

    identity_index_names sales_preferences_user: "sales_preferences_user"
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
      authorize_if expr(not is_nil(user_id) and user_id == ^actor(:user_id))
      authorize_if expr(is_nil(user_id))
    end

    policy action_type([:create, :update, :destroy]) do
      forbid_unless ReviewRelay.Policies.Checks.TenantMember
      authorize_if expr(not is_nil(user_id) and user_id == ^actor(:user_id))
      forbid_unless ReviewRelay.Policies.Checks.TenantAdmin
      authorize_if expr(is_nil(user_id))
    end
  end

  validations do
    validate match(:target_currency, ~r/^[A-Z]{3}$/)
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

    attribute :user_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :target_currency, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :user, ReviewRelay.Accounts.User,
      source_attribute: :user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :sales_preferences_user, [:user_id], nils_distinct?: false
  end
end
