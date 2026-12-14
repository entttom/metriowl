defmodule MetriOwl.Auth.OAuth.Config do
  @moduledoc """
  Settings of the OAuth server of the MCP endpoint. Defaults can be overridden with
  `config :metriowl, MetriOwl.Auth.OAuth, key: value` (read on every call, so tests can change them).

  * `issuer` – base URL of this server (default: the endpoint URL, e.g. `https://app.metriowl.com`). The MCP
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
  * mobile apps (`add-mobile-app-foundation`): `app_clients` – extra fixed app clients `[{client_id, redirect_uri}]`
    besides `metriowl-ios` and `metriowl-android` (a self-built app with its own relay, from
    `METRIOWL_APP_CLIENTS`); `device_refresh_idle_days` (90, no absolute limit); `max_devices_per_user` (10).
    Device sessions are bound to `issuer <> "/api/v1"` (`device_resource/0`).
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
    metadata_hosts: ["claude.ai", "claude.com", "chatgpt.com"],
    device_refresh_idle_days: 90,
    max_devices_per_user: 10
  ]

  # The MetriOwl apps: fixed public clients with exactly one redirect address each (private-use URI scheme in
  # reverse domain notation, RFC 8252 section 7.1). Only these may ask for a device session.
  @app_clients [
    {"metriowl-ios", "com.metriowl.app:/oauth/callback"},
    {"metriowl-android", "com.metriowl.app:/oauth/callback"}
  ]

  @doc "OAuth scopes of the authorization server; `mcp` is the only one with meaning, `offline_access` asks for refresh."
  def oauth_scopes, do: ["mcp", "offline_access"]

  @doc """
  API permissions a connected app can be given: the catalog of `MetriOwl.Auth.Permissions` (the MCP tools need
  them; `analytics:read` is always included). What a user can grant is limited by the tenant's matrix.
  """
  def api_scopes, do: MetriOwl.Auth.Permissions.names()

  @doc "Permissions that are not plain reads; they are off by default on the consent page."
  def write_scopes, do: Enum.reject(api_scopes(), &(MetriOwl.Auth.Permissions.get(&1).level == :read))

  def required_api_scope, do: "analytics:read"

  def get(key), do: Keyword.get(env(), key, Keyword.get(@defaults, key))

  def issuer do
    case get(:issuer) do
      value when is_binary(value) and value != "" -> String.trim_trailing(value, "/")
      _ -> MetriOwlWeb.Endpoint.url()
    end
  end

  def resource, do: issuer() <> "/api/mcp"

  @doc "Resource of device sessions of the mobile apps (RFC 8707): the REST API."
  def device_resource, do: issuer() <> "/api/v1"

  @doc """
  Fixed app clients `[{client_id, redirect_uri}]`: `metriowl-ios`, `metriowl-android` and the ones added with
  `config :metriowl, MetriOwl.Auth.OAuth, app_clients: [...]` (an entry with a known id replaces it).
  """
  def app_clients do
    extra =
      case get(:app_clients) do
        list when is_list(list) -> Enum.filter(list, &valid_app_client?/1)
        _ -> []
      end

    Enum.reject(@app_clients, fn {id, _} -> List.keymember?(extra, id, 0) end) ++ extra
  end

  defp valid_app_client?({id, uri}) when is_binary(id) and is_binary(uri),
    do: Regex.match?(~r/^[a-z0-9][a-z0-9._-]{2,63}$/, id) and byte_size(uri) in 1..300

  defp valid_app_client?(_), do: false

  @doc "The redirect address of an app client, or nil when `client_id` is no app client."
  def app_redirect_uri(client_id) when is_binary(client_id) do
    case List.keyfind(app_clients(), client_id, 0) do
      {_, uri} -> uri
      nil -> nil
    end
  end

  def app_redirect_uri(_), do: nil

  @doc """
  The private-use URI schemes (lower case) of the app clients' redirect addresses: `com.metriowl.app` and those of
  the extra clients from the configuration. The consent page leaves the web only for one of these.
  """
  def app_redirect_schemes do
    app_clients()
    |> Enum.map(fn {_, uri} -> URI.parse(uri).scheme end)
    |> Enum.reject(&(&1 in [nil, "http", "https"]))
    |> Enum.map(&String.downcase/1)
    |> Enum.uniq()
  end

  def redirect_targets do
    case get(:redirect_targets) do
      list when is_list(list) and list != [] -> list
      _ -> @known_targets
    end
  end

  defp env, do: Application.get_env(:metriowl, MetriOwl.Auth.OAuth, [])
end
