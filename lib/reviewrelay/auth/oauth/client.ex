defmodule ReviewRelay.Auth.OAuth.Client do
  @moduledoc """
  Server-wide table `oauth_clients`: OAuth clients of the MCP endpoint, registered dynamically (RFC 7591, `source`
  "dcr") or known from a client metadata document (`source` "cimd", `client_id` is its https address). All clients
  are public (PKCE, no secret). See `ReviewRelay.Auth.OAuth`.
  """
  use Ash.Resource,
    otp_app: :reviewrelay,
    domain: ReviewRelay.Control,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "oauth_clients"
    repo ReviewRelay.Repo

    custom_indexes do
      index ["created_ip"], name: "oauth_clients_created_ip_idx"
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
    attribute :client_id, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :source, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :client_name, :string, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :redirect_uris, {:array, :string}, allow_nil?: false, default: [], public?: true
    attribute :created_ip, :string, constraints: [allow_empty?: true, trim?: false], public?: true
    attribute :metadata_fetched_at, :utc_datetime_usec, public?: true
    attribute :last_used_at, :utc_datetime_usec, public?: true
    create_timestamp :created_at, writable?: true, public?: true
    update_timestamp :updated_at, writable?: true, public?: true
  end

  identities do
    identity :unique_client_id, [:client_id]
  end
end
