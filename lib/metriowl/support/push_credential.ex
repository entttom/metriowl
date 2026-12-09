defmodule MetriOwl.Support.PushCredential do
  @moduledoc """
  Table `support_push_credentials`: the push credentials of an app for one provider (`apns` or `fcm`), at most one per
  app and provider. Behaviour: `openspec/changes/add-in-app-support/specs/support/app-push`; logic in
  `MetriOwl.Support.PushCredentials`.

  * `config` holds the public parts (APNs: `key_id`, `team_id`, `bundle_id`, `environment`; FCM: `project_id`,
    `client_email`), `secret_encrypted` the secret (the `.p8` key resp. the service account JSON) encrypted with
    `MetriOwl.Crypto.encrypt_secret/2` (format `v2t.`). The secret is never shown again: the attribute is `sensitive`
    and its field policy lets only the system actor read it.
  * `last_error`: short code of the last rejection by the provider (`rejected`, `invalid`), set by the delivery job
    and shown as a warning in the settings; `verified_at`: last successful test or delivery.

  Tenant admins read and write (with access to the app); everything else is system work.
  """
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Support,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "support_push_credentials"
    repo MetriOwl.Repo

    migration_defaults id: "fragment(\"gen_random_uuid()::text\")",
                       config: "fragment(\"'{}'::jsonb\")"

    references do
      reference :app, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :provider, "support_push_credentials_provider_check",
        check: "provider IN('apns','fcm')",
        message: "is invalid"
    end

    identity_index_names support_push_credentials_unique: "support_push_credentials_unique"
  end

  field_policies do
    field_policy [:secret_encrypted] do
      authorize_if MetriOwl.Policies.Checks.SystemActor
    end

    field_policy :* do
      authorize_if always()
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass MetriOwl.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type([:read, :create, :update, :destroy]) do
      forbid_unless MetriOwl.Policies.Checks.TenantAdmin
      authorize_if {MetriOwl.Policies.Checks.AccessibleApp, attribute: :app_id}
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

    attribute :app_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :provider, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :config, :map, allow_nil?: false, default: %{}, public?: true

    attribute :secret_encrypted, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :last_error, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :verified_at, :utc_datetime_usec, allow_nil?: true, public?: true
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
    identity :support_push_credentials_unique, [:app_id, :provider]
  end
end
