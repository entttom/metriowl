defmodule ReviewRelay.AI.OpenaiSetting do
  @moduledoc """
  Table `openai_settings` (ported from the SQLite schema of the Node.js version) plus the AI access choice:

    * `access_mode` – `"own"` (the tenant's own provider and key) or `"server"` (the access of the server admin).
    * `provider`, `base_url`, `api_style` (`"responses"` | `"chat_completions"`), `fast_model` – own provider only;
      `fast_model` (blank = `model`) runs the background steps. See `ReviewRelay.AI.Providers`.
  """
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.AI,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "openai_settings"
    repo ReviewRelay.Repo
  end

  field_policies do
    # Security review finding 10: secret columns only for the system actor and tenant admins.
    field_policy [:api_key_encrypted] do
      authorize_if ReviewRelay.Policies.Checks.SystemActor
      authorize_if ReviewRelay.Policies.Checks.TenantAdmin
    end

    field_policy :* do
      authorize_if always()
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

    attribute :api_key_encrypted, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :model, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :system_prompt, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :access_mode, :string,
      allow_nil?: false,
      default: "own",
      constraints: [allow_empty?: false, trim?: true],
      public?: true

    attribute :provider, :string,
      allow_nil?: false,
      default: "openai",
      constraints: [allow_empty?: false, trim?: true],
      public?: true

    attribute :base_url, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: true], public?: true

    attribute :api_style, :string,
      allow_nil?: false,
      default: "responses",
      constraints: [allow_empty?: false, trim?: true],
      public?: true

    attribute :fast_model, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: true], public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end
end
