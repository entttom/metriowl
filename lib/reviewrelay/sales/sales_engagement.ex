defmodule ReviewRelay.Sales.SalesEngagement do
  @moduledoc """
  Table `sales_engagement`. Normalised store analytics rows. Not financial.

  **Apple** (App Store Analytics): `impression`, `page_view`, `tap`, `first_time_download`, `redownload`,
  `manual_update`, `auto_update`, `restore`.

  **Google Play** (bulk report `stats/installs`, `device` is always `nil`, `source_type` is the report file: `"overview"`
  = all countries together (use it for totals) or `"country"` = one row per country in `territory`; never add the two
  up): `install_user` (daily user installs: users that installed the app on at least one device that day),
  `uninstall_user`, `install_device` (daily device installs), `uninstall_device`, `update_device` (daily device
  upgrades) and `active_device` (active device installs, a **snapshot** of the day, not additive over days).
  `listing_visitor` and `listing_acquisition` (store listing performance) are reserved and not imported yet.
  Absent rows mean "no data", never zero.
  """
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Sales,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "sales_engagement"
    repo ReviewRelay.Repo

    custom_indexes do
      index [:metric_date]
    end

    references do
      reference :source, on_delete: :delete, index?: false
      reference :import, on_delete: :delete, index?: false
      reference :app, on_delete: :delete, index?: false
    end

    custom_indexes do
      index ["app_id", "metric_date", "measure"], name: "sales_engagement_app_date_idx"
      index ["import_id"], name: "sales_engagement_import_idx"
    end

    identity_index_names sales_engagement_unique: "sales_engagement_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    create :upsert do
      description "Idempotent write: inserts the row or updates the existing one with the same natural key."
      accept :*
      upsert? true
      upsert_identity :sales_engagement_unique
      upsert_fields {:replace_all_except, [:id, :created_at]}
    end
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      forbid_unless ReviewRelay.Policies.Checks.TenantMember
      authorize_if {ReviewRelay.Policies.Checks.AccessibleApp, attribute: :app_id}
    end

    policy action_type([:create, :update, :destroy]) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end
  end

  validations do
    validate one_of(:measure, [
               "impression",
               "page_view",
               "tap",
               "first_time_download",
               "redownload",
               "manual_update",
               "auto_update",
               "restore",
               "install_user",
               "uninstall_user",
               "install_device",
               "uninstall_device",
               "update_device",
               "active_device",
               "listing_visitor",
               "listing_acquisition"
             ])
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
    attribute :import_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :app_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :metric_date, :date, allow_nil?: false, public?: true
    attribute :measure, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :source_type, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :page_type, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :device, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :territory, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :count, :integer, allow_nil?: false, public?: true
    attribute :unique_count, :integer, allow_nil?: true, public?: true
    attribute :row_key, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :source, ReviewRelay.Sales.SalesSource,
      source_attribute: :source_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :import, ReviewRelay.Sales.SalesImport,
      source_attribute: :import_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :app, ReviewRelay.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :sales_engagement_unique, [:source_id, :row_key]
  end
end
