defmodule ReviewRelay.AI.AIPrivacySetting do
  @moduledoc "Table `ai_privacy_settings` (ported 1:1 from the SQLite schema of the Node.js version)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.AI,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "ai_privacy_settings"
    repo ReviewRelay.Repo

    check_constraints do
      check_constraint :id, "ai_privacy_settings_id_check_0", check: "id=1", message: "is invalid"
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
      access_type :strict
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end

    policy action_type([:create, :update, :destroy]) do
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end
  end

  multitenancy do
    strategy :context
  end

  attributes do
    attribute :id, :integer, primary_key?: true, allow_nil?: false, default: 1, public?: true
    attribute :enabled, :boolean, allow_nil?: false, default: true, public?: true
    attribute :redact_email, :boolean, allow_nil?: false, default: true, public?: true
    attribute :redact_phone, :boolean, allow_nil?: false, default: true, public?: true
    attribute :redact_order_ids, :boolean, allow_nil?: false, default: true, public?: true
    attribute :redact_account_ids, :boolean, allow_nil?: false, default: true, public?: true

    attribute :custom_patterns, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    update_timestamp :updated_at, writable?: true, public?: true
  end
end
