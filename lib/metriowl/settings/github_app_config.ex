defmodule MetriOwl.Settings.GithubAppConfig do
  @moduledoc """
  Table `github_app_config` (ported from the SQLite schema of the Node.js version): the GitHub App of the tenant.

  Change `add-github-issues-inbox` adds `client_secret_encrypted` (user authorization), `webhook_secret_encrypted`
  (signature of the webhook events) and `webhook_last_event_at` (last event with a valid signature, shown in the
  setup checklist). Secrets are encrypted with `MetriOwl.Crypto.encrypt_secret/2` and never shown.
  """
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Settings,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "github_app_config"
    repo MetriOwl.Repo

    check_constraints do
      check_constraint :id, "github_app_config_id_check_0", check: "id=1", message: "is invalid"
    end
  end

  field_policies do
    # Security review finding 10: secret columns only for the system actor and tenant admins.
    field_policy [:private_key_encrypted, :client_secret_encrypted, :webhook_secret_encrypted] do
      authorize_if MetriOwl.Policies.Checks.SystemActor
      authorize_if MetriOwl.Policies.Checks.TenantAdmin
    end

    field_policy :* do
      authorize_if always()
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  # Real rules (Settings area): contains secrets or server-side state; tenant admins only.
  policies do
    bypass MetriOwl.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy always() do
      authorize_if MetriOwl.Policies.Checks.TenantAdmin
    end
  end

  multitenancy do
    strategy :context
  end

  attributes do
    attribute :id, :integer, primary_key?: true, allow_nil?: false, default: 1, public?: true
    attribute :app_id, :integer, allow_nil?: false, public?: true
    attribute :client_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :slug, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :name, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :owner_login, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :private_key_encrypted, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :client_secret_encrypted, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :webhook_secret_encrypted, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :webhook_last_event_at, :utc_datetime_usec, allow_nil?: true, public?: true

    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end
end
