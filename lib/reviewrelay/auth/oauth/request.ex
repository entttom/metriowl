defmodule ReviewRelay.Auth.OAuth.Request do
  @moduledoc """
  Server-wide table `oauth_authorization_requests`: a checked `GET /oauth/authorize` waiting for the user's consent
  (10 minutes, used once). See `ReviewRelay.Auth.OAuth`.
  """
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Control,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "oauth_authorization_requests"
    repo ReviewRelay.Repo

    references do
      reference :client, on_delete: :delete, index?: true
    end

    custom_indexes do
      index ["expires_at"], name: "oauth_authorization_requests_expires_idx"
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
    attribute :redirect_uri, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :state, :string, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :code_challenge, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :resource, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :scope, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :expires_at, :utc_datetime_usec, allow_nil?: false, public?: true
    attribute :consumed_at, :utc_datetime_usec, public?: true
    create_timestamp :created_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :client, ReviewRelay.Auth.OAuth.Client, allow_nil?: false, public?: true
  end
end
