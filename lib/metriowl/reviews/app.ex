defmodule MetriOwl.Reviews.App do
  @moduledoc "Table `apps` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Reviews,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "apps"
    repo MetriOwl.Repo

    references do
      reference :google_play_connection, on_delete: :nilify, index?: false
      reference :telegram_target, on_delete: :nilify, index?: false
      reference :connection, on_delete: :restrict, index?: false
    end

    check_constraints do
      check_constraint :response_max_chars, "apps_response_max_chars_check_0",
        check: "response_max_chars IS NULL OR response_max_chars BETWEEN 100 AND 4000",
        message: "is invalid"

      check_constraint :sla_low_hours, "apps_sla_low_hours_check_1",
        check: "sla_low_hours BETWEEN 1 AND 720",
        message: "is invalid"

      check_constraint :sla_normal_hours, "apps_sla_normal_hours_check_2",
        check: "sla_normal_hours BETWEEN 1 AND 720",
        message: "is invalid"
    end

    custom_indexes do
      index ["google_play_enabled", "google_play_connection_id", "google_package_name"], name: "apps_google_play_idx"

      index ["connection_id", "apple_id"],
        name: "apps_connection_apple_unique",
        unique: true,
        where: "connection_id IS NOT NULL"

      # One package name per tenant (case-insensitive); NULL and '' (imported data) mean "none". The domain checks
      # this under the `android-app:<tenant>` lock (`AndroidApps.assert_package_available/3`); the index is the
      # last line of defence. The tenant migration skips it in a schema that already holds duplicates.
      index ["lower(google_package_name)"],
        name: "apps_google_package_name_unique",
        unique: true,
        where: "google_package_name IS NOT NULL AND google_package_name <> ''",
        error_fields: [:google_package_name],
        message: "is already assigned to another app"
    end
  end

  field_policies do
    # Security review finding 10: secret columns only for the system actor and tenant admins.
    field_policy [:github_token_encrypted] do
      authorize_if MetriOwl.Policies.Checks.SystemActor
      authorize_if MetriOwl.Policies.Checks.TenantAdmin
    end

    field_policy :* do
      authorize_if always()
    end
  end

  actions do
    defaults [:read, create: :*, update: :*]

    destroy :destroy do
      primary? true
      # The attachment files of the support area are not removed by the database cascade.
      require_atomic? false
      change MetriOwl.Support.Changes.EraseFilesOnAppDestroy
    end
  end

  policies do
    bypass MetriOwl.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      forbid_unless MetriOwl.Policies.Checks.TenantMember
      authorize_if {MetriOwl.Policies.Checks.AccessibleApp, attribute: :id}
    end

    policy action_type([:create, :update, :destroy]) do
      forbid_unless MetriOwl.Policies.Checks.TenantAdmin
      authorize_if {MetriOwl.Policies.Checks.AccessibleApp, attribute: :id}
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

    attribute :connection_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :apple_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :name, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :bundle_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :primary_locale, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :enabled, :boolean, allow_nil?: false, default: true, public?: true

    attribute :telegram_target_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :ai_prompt, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :model_override, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :support_email, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :support_url, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :tone, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :addressing, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :known_issues, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :allowed_claims, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :forbidden_claims, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :response_max_chars, :integer, allow_nil?: true, public?: true
    attribute :requires_admin_approval, :boolean, allow_nil?: false, default: false, public?: true
    attribute :auto_classify_reviews, :boolean, allow_nil?: false, default: false, public?: true
    attribute :github_repo, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :github_token_encrypted, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :sla_enabled, :boolean, allow_nil?: false, default: false, public?: true
    attribute :sla_low_hours, :integer, allow_nil?: false, default: 4, public?: true
    attribute :sla_normal_hours, :integer, allow_nil?: false, default: 24, public?: true

    attribute :google_play_connection_id, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :google_package_name, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :google_play_enabled, :boolean, allow_nil?: false, default: false, public?: true
    attribute :google_last_polled_at, :utc_datetime_usec, allow_nil?: true, public?: true

    attribute :google_last_error, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :last_polled_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :last_error, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    has_many :repositories, MetriOwl.Reviews.AppRepository do
      destination_attribute :app_id
      sort position: :asc, created_at: :asc
      public? true
    end

    has_one :default_repository, MetriOwl.Reviews.AppRepository do
      destination_attribute :app_id
      filter expr(is_default == true)
      public? true
    end

    belongs_to :google_play_connection, MetriOwl.Reviews.GooglePlayConnection,
      source_attribute: :google_play_connection_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :telegram_target, MetriOwl.Notifications.TelegramTarget,
      source_attribute: :telegram_target_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :connection, MetriOwl.Reviews.AppStoreConnection,
      source_attribute: :connection_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end
end
