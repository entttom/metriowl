defmodule ReviewRelay.Auth.OAuth.AccessToken do
  @moduledoc "Server-wide table `oauth_access_tokens`: short-lived access tokens of the MCP endpoint (sha256 only)."
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Control,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "oauth_access_tokens"
    repo ReviewRelay.Repo

    references do
      reference :grant, on_delete: :delete, index?: true
    end

    custom_indexes do
      index ["expires_at"], name: "oauth_access_tokens_expires_idx"
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass ReviewRelay.Policies.Checks.SystemActor do
      authorize_if always()
    end

    # Security state of the OAuth server: written and read only by `ReviewRelay.Auth.OAuth` (system actor).
    policy always() do
      forbid_if always()
    end
  end

  attributes do
    attribute :token_hash, :string,
      primary_key?: true,
      allow_nil?: false,
      sensitive?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :expires_at, :utc_datetime_usec, allow_nil?: false, public?: true
    create_timestamp :created_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :grant, ReviewRelay.Auth.OAuth.Grant, allow_nil?: false, public?: true
  end
end
