defmodule ReviewRelay.Notifications.TelegramTarget do
  @moduledoc "Table `telegram_targets` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Notifications,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "telegram_targets"
    repo ReviewRelay.Repo

    references do
      reference :bot, on_delete: :delete, index?: false
    end

    identity_index_names telegram_targets_bot_chat_unique: "telegram_targets_bot_chat_unique"
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    create :register do
      description "Adds a Telegram target chat (admin)."
      accept [:bot_id, :name, :chat_id, :allowed_user_ids, :is_default, :enabled]
    end

    update :edit do
      description "Updates a Telegram target chat (admin)."
      accept [:bot_id, :name, :chat_id, :allowed_user_ids, :is_default, :enabled]
    end

    destroy :remove do
      description "Deletes a Telegram target (admin)."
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

    attribute :bot_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :name, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :chat_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :allowed_user_ids, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :is_default, :boolean, allow_nil?: false, default: false, public?: true
    attribute :enabled, :boolean, allow_nil?: false, default: true, public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :bot, ReviewRelay.Notifications.TelegramBot,
      source_attribute: :bot_id,
      define_attribute?: false,
      attribute_type: :string,
      public?: true
  end

  identities do
    identity :telegram_targets_bot_chat_unique, [:bot_id, :chat_id]
  end
end
