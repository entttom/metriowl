defmodule ReviewRelay.Control.AIServerSetting do
  @moduledoc """
  Table `ai_server_settings` (singleton, id 1): the AI access the server administrator provides to all tenants
  (provider, base URL, API style, encrypted key, models, prices) and the default monthly cost limit for tenants that
  use it. See `ReviewRelay.AI.ServerAccess`.
  """
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Control,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "ai_server_settings"
    repo ReviewRelay.Repo

    check_constraints do
      check_constraint :id, "ai_server_settings_id_check", check: "id=1", message: "is invalid"
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    policy always() do
      authorize_if ReviewRelay.Policies.Checks.ServerAdmin
    end
  end

  attributes do
    attribute :id, :integer, primary_key?: true, allow_nil?: false, default: 1, public?: true

    attribute :api_key_encrypted, :string,
      allow_nil?: true,
      constraints: [allow_empty?: true, trim?: false],
      sensitive?: true,
      public?: true

    attribute :provider, :string,
      allow_nil?: false,
      default: "openai",
      constraints: [allow_empty?: false, trim?: true],
      public?: true

    attribute :base_url, :string,
      allow_nil?: false,
      default: "https://api.openai.com/v1",
      constraints: [allow_empty?: false, trim?: true],
      public?: true

    attribute :api_style, :string,
      allow_nil?: false,
      default: "responses",
      constraints: [allow_empty?: false, trim?: true],
      public?: true

    attribute :model, :string,
      allow_nil?: false,
      default: "gpt-5.6-luna",
      constraints: [allow_empty?: false, trim?: true],
      public?: true

    attribute :fast_model, :string, allow_nil?: true, constraints: [allow_empty?: true, trim?: true], public?: true
    attribute :model_input_price, :float, allow_nil?: true, public?: true
    attribute :model_output_price, :float, allow_nil?: true, public?: true
    attribute :fast_model_input_price, :float, allow_nil?: true, public?: true
    attribute :fast_model_output_price, :float, allow_nil?: true, public?: true
    attribute :default_monthly_limit_usd, :float, allow_nil?: true, public?: true
    attribute :warning_percent, :integer, allow_nil?: false, default: 80, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end
end
