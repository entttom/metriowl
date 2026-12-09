defmodule MetriOwl.Support.SupportSetting do
  @moduledoc """
  Table `support_settings`: support settings per app (`app_id` set) and the workspace row (`app_id` NULL).

  * Per app: `expected_response` (expected response time shown in the chat; the value set is defined with the
    settings page), `away_text` (map locale → text, e.g. `%{"de" => "…", "en" => "…"}`) and the switches for
    shake-to-report, screenshot reporting and the crash prompt of the SDK.
  * Workspace row (`app_id` NULL): `retention_days`, the number of days after which resolved or inactive
    conversations are deleted (default 365). The column is only read on the workspace row.

  Members read, tenant admins write (and the system actor); at most one row per app and one workspace row.
  """
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Support,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "support_settings"
    repo MetriOwl.Repo

    migration_defaults id: "fragment(\"gen_random_uuid()::text\")",
                       away_text: "fragment(\"'{}'::jsonb\")",
                       shake_enabled: "true",
                       screenshot_enabled: "true",
                       crash_prompt_enabled: "true"

    references do
      reference :app, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :retention_days, "support_settings_retention_days_check",
        check: "retention_days BETWEEN 7 AND 3650",
        message: "is invalid"
    end

    identity_index_names support_settings_unique: "support_settings_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass MetriOwl.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      forbid_unless MetriOwl.Policies.Checks.TenantMember
      authorize_if {MetriOwl.Policies.Checks.AccessibleApp, attribute: :app_id, allow_nil: true}
    end

    policy action_type([:create, :update, :destroy]) do
      forbid_unless MetriOwl.Policies.Checks.TenantAdmin
      authorize_if {MetriOwl.Policies.Checks.AccessibleApp, attribute: :app_id, allow_nil: true}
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

    attribute :app_id, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :expected_response, :string,
      allow_nil?: false,
      default: "",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :away_text, :map, allow_nil?: false, default: %{}, public?: true
    attribute :retention_days, :integer, allow_nil?: false, default: 365, public?: true
    attribute :shake_enabled, :boolean, allow_nil?: false, default: true, public?: true
    attribute :screenshot_enabled, :boolean, allow_nil?: false, default: true, public?: true
    attribute :crash_prompt_enabled, :boolean, allow_nil?: false, default: true, public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :app, MetriOwl.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :support_settings_unique, [:app_id], nils_distinct?: false
  end
end
