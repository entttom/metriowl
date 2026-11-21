defmodule ReviewRelay.Auth.OAuth.RefreshToken do
  @moduledoc """
  Server-wide table `oauth_refresh_tokens`: rotating refresh tokens (sha256 only). A superseded token stays as long as
  its connection exists, so presenting it again after the grace period is detected as reuse. `successor` holds the
  next token pair sealed with a key derived from the superseded token (`ReviewRelay.Auth.OAuth.Secrets`), so a retry
  within the grace period gets the same pair again; it is cleared once the grace period is over.
  """
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Control,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "oauth_refresh_tokens"
    repo ReviewRelay.Repo

    references do
      reference :grant, on_delete: :delete, index?: true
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
    uuid_primary_key :id

    attribute :token_hash, :string,
      allow_nil?: false,
      sensitive?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :superseded_at, :utc_datetime_usec, public?: true
    attribute :successor, :string, sensitive?: true, constraints: [allow_empty?: true, trim?: false], public?: true
    create_timestamp :created_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :grant, ReviewRelay.Auth.OAuth.Grant, allow_nil?: false, public?: true
  end

  identities do
    identity :unique_token_hash, [:token_hash]
  end
end
