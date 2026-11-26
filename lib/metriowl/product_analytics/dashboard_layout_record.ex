defmodule MetriOwl.ProductAnalytics.DashboardLayoutRecord do
  @moduledoc """
  Table `pa_dashboard_layouts`: the personal layout of the product analytics overview (order, width, collapsed and
  hidden blocks, the events of the comparison chart) of one user, see `MetriOwl.ProductAnalytics.DashboardLayout`.
  Only its owner reads and changes it; deleted with the user (foreign key).
  """
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.ProductAnalytics,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "pa_dashboard_layouts"
    repo MetriOwl.Repo

    migration_defaults id: "fragment(\"gen_random_uuid()::text\")"

    # The layout goes with its user.
    references do
      reference :user, on_delete: :delete, index?: false
    end

    identity_index_names pa_dashboard_layouts_unique: "pa_dashboard_layouts_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass MetriOwl.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy always() do
      forbid_unless MetriOwl.Policies.Checks.TenantMember
      authorize_if expr(user_id == ^actor(:user_id))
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

    attribute :scope, :string,
      allow_nil?: false,
      default: "overview",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :layout_json, :string,
      allow_nil?: false,
      default: "[]",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :user, MetriOwl.Accounts.User,
      source_attribute: :user_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :pa_dashboard_layouts_unique, [:user_id, :scope]
  end
end
