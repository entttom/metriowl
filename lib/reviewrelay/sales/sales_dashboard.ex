defmodule ReviewRelay.Sales.SalesDashboard do
  @moduledoc """
  Table `sales_dashboards`: the saved views of `/sales` (`scope` `"sales"`, `ReviewRelay.Sales.Dashboards`) and of the
  personal overview `/` (`scope` `"home"`, `ReviewRelay.Sales.HomeViews`).

  * `user_id` set: a personal dashboard, only its owner reads and changes it.
  * `user_id` `nil`: a team template, every member of the tenant reads it, only admins create, change or delete it.

  `filters_json` holds the URL params of the filters (`Sales.Filters.to_params/1`, a relative `period` stays relative),
  `layout_json` the blocks of the page in display order (`Sales.DashboardLayout`). `last_used_at` decides which
  dashboard `/sales` opens on any device. `default_template` marks the one team template of a scope that new members
  start from.
  """
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Sales,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "sales_dashboards"
    repo ReviewRelay.Repo

    references do
      reference :user, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["user_id", "position"], name: "sales_dashboards_user_idx"
      index ["scope", "user_id"], name: "sales_dashboards_scope_idx"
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
      authorize_if expr(not is_nil(user_id) and user_id == ^actor(:user_id))
      authorize_if expr(is_nil(user_id))
    end

    policy action_type(:create) do
      forbid_unless ReviewRelay.Policies.Checks.TenantMember
      authorize_if ReviewRelay.Sales.Checks.DashboardCreate
    end

    policy action_type([:update, :destroy]) do
      forbid_unless ReviewRelay.Policies.Checks.TenantMember
      authorize_if expr(not is_nil(user_id) and user_id == ^actor(:user_id))
      forbid_unless ReviewRelay.Policies.Checks.TenantAdmin
      authorize_if expr(is_nil(user_id))
    end
  end

  validations do
    validate string_length(:name, min: 1, max: 60)
    validate numericality(:position, greater_than_or_equal_to: 0, less_than: 10_000)
    validate one_of(:scope, ["sales", "home"])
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
    attribute :name, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :position, :integer, allow_nil?: false, default: 0, public?: true

    attribute :filters_json, :string,
      allow_nil?: false,
      default: "{}",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :layout_json, :string,
      allow_nil?: false,
      default: "[]",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :scope, :string,
      allow_nil?: false,
      default: "sales",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :default_template, :boolean, allow_nil?: false, default: false, public?: true
    attribute :last_used_at, :utc_datetime_usec, allow_nil?: true, public?: true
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
end
