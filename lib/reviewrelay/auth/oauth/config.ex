defmodule ReviewRelay.Auth.OAuth.Config do
  @moduledoc """
  Settings of the OAuth server of the MCP endpoint. Defaults can be overridden with
  `config :reviewrelay, ReviewRelay.Auth.OAuth, key: value` (read on every call, so tests can change them).

  * `issuer` – base URL of this server (default: the endpoint URL, e.g. `https://app.reviewrelay.org`). The MCP
    resource is `issuer <> "/api/mcp"`; tokens are bound to exactly that address (RFC 8707).
  * `redirect_targets` – where the browser may be sent back after sign-in: `{host, paths}` with `paths` a list of
    exact paths (a trailing slash allows one more segment) or `:any`. Default: the published callback paths of
    claude.ai/claude.com and chatgpt.com. Loopback addresses (`http://localhost|127.0.0.1|[::1]:<port>`) for CLI
    clients (Claude Code, Codex …) are allowed unless `allow_loopback: false`.
  * `metadata_hosts` – hosts whose client metadata documents (CIMD) may be fetched.
  * lifetimes: `access_ttl_seconds` (3600), `refresh_idle_days` (30), `refresh_absolute_days` (180),
    `refresh_grace_seconds` (60), `code_ttl_seconds` (60), `request_ttl_seconds` (600), `fresh_login_seconds` (600:
    an older sign-in must confirm the connection with the password or a 2FA code; 0 = always).
  * abuse limits: `max_unused_clients` (5000), `max_unused_clients_per_ip` (200), `max_unused_metadata_clients` (200).
  """

  @known_targets [
    {"claude.ai", ["/api/mcp/auth_callback"]},
    {"claude.com", ["/api/mcp/auth_callback"]},
    {"chatgpt.com", ["/connector_platform_oauth_redirect", "/connector/oauth/"]}
  ]

  @defaults [
    access_ttl_seconds: 3600,
    refresh_idle_days: 30,
    refresh_absolute_days: 180,
    refresh_grace_seconds: 60,
    code_ttl_seconds: 60,
    request_ttl_seconds: 600,
    fresh_login_seconds: 600,
    allow_loopback: true,
    max_unused_clients: 5000,
    max_unused_clients_per_ip: 200,
    max_unused_metadata_clients: 200,
    metadata_hosts: ["claude.ai", "claude.com", "chatgpt.com"]
  ]

  @doc "OAuth scopes of the authorization server; `mcp` is the only one with meaning, `offline_access` asks for refresh."
  def oauth_scopes, do: ["mcp", "offline_access"]

  @doc "API scopes a connected app can be given (the MCP tools need them; `analytics:read` is always included)."
  def api_scopes,
    do: ["analytics:read", "reviews:read", "incidents:read", "usage:read", "notes:write", "responses:write"]

  @doc "Scopes that write; only admins and editors can grant them, and they are off by default on the consent page."
  def write_scopes, do: ["notes:write", "responses:write"]

  def required_api_scope, do: "analytics:read"

  def get(key), do: Keyword.get(env(), key, Keyword.get(@defaults, key))

  def issuer do
    case get(:issuer) do
      value when is_binary(value) and value != "" -> String.trim_trailing(value, "/")
      _ -> ReviewRelayWeb.Endpoint.url()
    end
  end

  def resource, do: issuer() <> "/api/mcp"

  def redirect_targets do
    case get(:redirect_targets) do
      list when is_list(list) and list != [] -> list
      _ -> @known_targets
    end
  end

  defp env, do: Application.get_env(:reviewrelay, ReviewRelay.Auth.OAuth, [])
end
