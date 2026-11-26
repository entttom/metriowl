defmodule MetriOwl.Auth.OAuth.Code do
  @moduledoc "Server-wide table `oauth_authorization_codes`: one-time codes (sha256), 60 seconds, bound to PKCE."
  use Ash.Resource,
    otp_app: :metriowl,
    domain: MetriOwl.Control,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "oauth_authorization_codes"
    repo MetriOwl.Repo

    references do
      reference :grant, on_delete: :delete, index?: true
      reference :client, on_delete: :delete, index?: true
    end
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]
  end

  policies do
    bypass MetriOwl.Policies.Checks.SystemActor do
      authorize_if always()
    end

    # Security state of the OAuth server: written and read only by `MetriOwl.Auth.OAuth` (system actor).
    policy always() do
      forbid_if always()
    end
  end

  attributes do
    attribute :code_hash, :string,
      primary_key?: true,
      allow_nil?: false,
      sensitive?: true,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :redirect_uri, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true

    attribute :code_challenge, :string,
      allow_nil?: false,
      constraints: [allow_empty?: true, trim?: false],
      public?: true

    attribute :expires_at, :utc_datetime_usec, allow_nil?: false, public?: true
    attribute :consumed_at, :utc_datetime_usec, public?: true
    create_timestamp :created_at, writable?: true, public?: true
  end

  relationships do
    belongs_to :grant, MetriOwl.Auth.OAuth.Grant, allow_nil?: false, public?: true
    belongs_to :client, MetriOwl.Auth.OAuth.Client, allow_nil?: false, public?: true
  end
end
