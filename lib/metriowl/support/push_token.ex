defmodule MetriOwl.Support.PushToken do
  @moduledoc """
  Table `support_push_tokens`: the push token of an installation (at most one per installation; a new token
  replaces the old one). `provider` is `apns` or `fcm`, `environment` `production` or `sandbox` (APNs picks the host
  by it). The token is stored encrypted (`MetriOwl.Crypto.encrypt_secret/2`) and never readable by users: the whole
  resource is system work (app endpoints, delivery job). Deleted with its installation (foreign key), so deleting the
  installation's data (`MetriOwl.Support.Privacy`) and the retention job remove it too.
  """
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Support,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "support_push_tokens"
    repo MetriOwl.Repo

    migration_defaults id: "fragment(\"gen_random_uuid()::text\")",
                       environment: "\"production\""

    references do
      reference :app, on_delete: :delete, index?: false
      reference :installation, on_delete: :delete, index?: false
    end

    check_constraints do
      check_constraint :provider, "support_push_tokens_provider_check",
        check: "provider IN('apns','fcm')",
        message: "is invalid"

      check_constraint :environment, "support_push_tokens_environment_check",
        check: "environment IN('production','sandbox')",
        message: "is invalid"
    end

    custom_indexes do
      index ["app_id", "provider"], name: "support_push_tokens_app_idx"
    end

    identity_index_names support_push_tokens_unique: "support_push_tokens_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass MetriOwl.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy always() do
      forbid_if always()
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

    attribute :installation_ref, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :provider, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :environment, :string,
      allow_nil?: false,
      default: "production",
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :token_encrypted, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :app, MetriOwl.Reviews.App,
      source_attribute: :app_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true

    belongs_to :installation, MetriOwl.Support.SupportInstallation,
      source_attribute: :installation_ref,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :support_push_tokens_unique, [:installation_ref]
  end
end
