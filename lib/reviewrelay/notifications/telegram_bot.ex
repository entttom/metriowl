defmodule ReviewRelay.Notifications.TelegramBot do
  @moduledoc "Table `telegram_bots` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Notifications,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "telegram_bots"
    repo ReviewRelay.Repo

    check_constraints do
      check_constraint :update_offset, "telegram_bots_update_offset_check_0",
        check: "update_offset>=0",
        message: "is invalid"
    end
  end

  field_policies do
    # Security review finding 10: secret columns only for the system actor and tenant admins.
    field_policy [:token_encrypted, :webhook_secret_encrypted] do
      authorize_if ReviewRelay.Policies.Checks.SystemActor
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end

    field_policy :* do
      authorize_if always()
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    create :register do
      description "Adds a Telegram bot (admin). The token is encrypted; a legacy webhook secret is generated."
      accept [:name, :username, :enabled]
      argument :token, :string, sensitive?: true, constraints: [allow_empty?: true, trim?: false]
      argument :webhook_secret, :string, sensitive?: true, constraints: [allow_empty?: true, trim?: false]

      change {ReviewRelay.Notifications.Changes.EncryptSecret,
              argument: :token, attribute: :token_encrypted, required: true}

      change {ReviewRelay.Notifications.Changes.EncryptSecret,
              argument: :webhook_secret,
              attribute: :webhook_secret_encrypted,
              generate: &ReviewRelay.Crypto.random_webhook_secret/0}
    end

    update :edit do
      description "Updates a Telegram bot (admin). A blank token keeps the stored one."
      require_atomic? false

      accept [
        :name,
        :username,
        :enabled,
        :update_offset,
        :polling_last_ok_at,
        :webhook_configured_at,
        :last_error
      ]

      argument :token, :string, sensitive?: true, constraints: [allow_empty?: true, trim?: false]
      change {ReviewRelay.Notifications.Changes.EncryptSecret, argument: :token, attribute: :token_encrypted}
    end

    destroy :remove do
      description "Deletes a Telegram bot and its targets (admin)."
    end
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy action_type(:read) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end

    policy action([:register, :edit, :remove]) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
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

    attribute :name, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :username, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :token_encrypted, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :webhook_secret_encrypted, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :enabled, :boolean, allow_nil?: false, default: true, public?: true
    attribute :webhook_configured_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :update_offset, :integer, allow_nil?: false, default: 0, public?: true
    attribute :polling_last_ok_at, :utc_datetime_usec, allow_nil?: true, public?: true
    attribute :last_error, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end
end
