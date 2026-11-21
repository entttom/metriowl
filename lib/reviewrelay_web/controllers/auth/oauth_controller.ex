defmodule ReviewRelayWeb.OAuthController do
  @moduledoc """
  Public endpoints of the OAuth server of the MCP endpoint (`ReviewRelay.Auth.OAuth`, `docs/MCP.md`):

      GET  /.well-known/oauth-protected-resource[/api/mcp]   RFC 9728: who issues tokens for /api/mcp
      GET  /.well-known/oauth-authorization-server           RFC 8414: server metadata
      POST /api/oauth/register                               RFC 7591: client registration (JSON)
      GET  /oauth/authorize                                  start of the sign-in (browser)
      POST /api/oauth/token                                  redeem a code, refresh (form)
      POST /api/oauth/revoke                                 RFC 7009: revocation (form)

  Errors come in the OAuth format (`{error, error_description}`) with `Cache-Control: no-store`. Metadata,
  registration, token and revocation answer CORS for any origin without credentials (browser-based clients such as
  the MCP Inspector); they work with the presented secrets only, never with cookies.
  """
  use ReviewRelayWeb, :controller

  require Logger

  alias ReviewRelay.Auth.{ClientIP, OAuth}
  alias ReviewRelay.Auth.OAuth.{Clients, Error}
  alias ReviewRelayWeb.AuthFeedback

  @authorize_per_minute 120
  @register_per_hour 300

  # ------------------------------------------------------------------------------------------- metadata

  def protected_resource(conn, params) do
    case params["path"] do
      nil -> metadata(conn, OAuth.protected_resource_metadata())
      ["api", "mcp"] -> metadata(conn, OAuth.protected_resource_metadata())
      _ -> conn |> cors() |> oauth_error(Error.new("not_found", "unknown resource", 404))
    end
  end

  def authorization_server(conn, _params), do: metadata(conn, OAuth.authorization_server_metadata())

  defp metadata(conn, body) do
    conn
    |> cors()
    |> put_resp_header("cache-control", "public, max-age=300")
    |> json(body)
  end

  @doc "CORS preflight of the metadata, registration, token and revocation endpoints."
  def preflight(conn, _params) do
    conn
    |> cors()
    |> put_resp_header("access-control-allow-methods", "GET, POST, OPTIONS")
    |> put_resp_header("access-control-allow-headers", "Content-Type, Authorization, MCP-Protocol-Version")
    |> put_resp_header("access-control-max-age", "600")
    |> send_resp(204, "")
  end

  defp cors(conn), do: put_resp_header(conn, "access-control-allow-origin", "*")

  # ------------------------------------------------------------------------------------------- registration

  def register(conn, _params) do
    ip = ClientIP.from_conn(conn)

    cond do
      not allowed?("oauth-register:" <> Clients.ip_key(ip), 3_600_000, @register_per_hour) ->
        conn |> cors() |> oauth_error(Error.new("temporarily_unavailable", "too many requests", 429))

      not json?(conn) ->
        conn |> cors() |> oauth_error(Error.new("invalid_client_metadata", "client metadata must be a JSON object"))

      true ->
        body = Clients.register(conn.body_params, ip)
        conn |> cors() |> no_store() |> put_status(201) |> json(body)
    end
  rescue
    error in Error -> conn |> cors() |> oauth_error(error)
  end

  # ------------------------------------------------------------------------------------------- token

  def token(conn, _params) do
    params = conn.body_params

    result =
      cond do
        not form?(conn) ->
          {:error, Error.new("invalid_request", "grant_type is required (application/x-www-form-urlencoded body)")}

        params["grant_type"] == "authorization_code" ->
          OAuth.exchange_code(params, ClientIP.from_conn(conn))

        params["grant_type"] == "refresh_token" ->
          OAuth.refresh(params, ClientIP.from_conn(conn))

        params["grant_type"] in [nil, ""] ->
          {:error, Error.new("invalid_request", "grant_type is required")}

        true ->
          {:error, Error.new("unsupported_grant_type", "only authorization_code and refresh_token are supported")}
      end

    case result do
      {:ok, body} -> conn |> cors() |> no_store() |> put_resp_header("pragma", "no-cache") |> json(body)
      {:error, %Error{} = error} -> conn |> cors() |> oauth_error(error)
    end
  end

  def revoke(conn, _params) do
    if form?(conn) do
      case OAuth.revoke_token(conn.body_params) do
        :ok -> conn |> cors() |> no_store() |> send_resp(200, "")
        {:error, %Error{} = error} -> conn |> cors() |> oauth_error(error)
      end
    else
      conn
      |> cors()
      |> oauth_error(Error.new("invalid_request", "token is required (application/x-www-form-urlencoded body)"))
    end
  end

  # ------------------------------------------------------------------------------------------- authorize

  @doc """
  `GET /oauth/authorize`: checks the request. Unconfirmed client or redirect address → fixed error page (never a
  redirect); errors after that go back to the app; otherwise on to the consent page, through the sign-in when
  nobody is signed in.
  """
  def authorize(conn, params) do
    ip = ClientIP.from_conn(conn)

    if allowed?("oauth-authorize:" <> Clients.ip_key(ip), 60_000, @authorize_per_minute) do
      # Apps often open the sign-in as a popup and wait for it; keep the opener (the page default would cut it).
      conn = conn |> no_store() |> put_resp_header("cross-origin-opener-policy", "unsafe-none")

      case OAuth.start_authorization(params, ip) do
        {:consent, request_id} -> to_consent(conn, request_id)
        {:redirect, url} -> redirect(conn, external: url)
        {:error_page, _status, error} -> AuthFeedback.error(conn, "/oauth/consent", error)
      end
    else
      AuthFeedback.error(
        conn,
        "/oauth/consent",
        ReviewRelay.UserError.new("Zu viele Anfragen. Bitte kurz warten.", "Too many requests. Please wait a moment.")
      )
    end
  rescue
    error ->
      Logger.error("[oauth] authorization failed: #{Exception.message(error) |> String.slice(0, 300)}")
      AuthFeedback.generic(conn, "/oauth/consent")
  end

  @doc "`GET /oauth/login?request=…`: sign in first, then back to the consent page of that request."
  def login(conn, params) do
    case params["request"] do
      id when is_binary(id) and byte_size(id) == 36 -> to_consent(conn, id)
      _ -> redirect(conn, to: "/login")
    end
  end

  defp to_consent(conn, request_id) do
    path = "/oauth/consent?" <> URI.encode_query(%{request: request_id})

    case conn.assigns[:current_actor] do
      %ReviewRelay.Actor{kind: :user} -> redirect(conn, to: path)
      _ -> conn |> put_session("return_to", path) |> redirect(to: "/login")
    end
  end

  # ------------------------------------------------------------------------------------------- helpers

  defp oauth_error(conn, %Error{status: status} = error) do
    conn |> no_store() |> put_status(status) |> json(Error.body(error))
  end

  defp no_store(conn), do: put_resp_header(conn, "cache-control", "no-store")

  defp allowed?(key, window_ms, limit), do: match?({:allow, _}, ReviewRelay.MachineRateLimit.hit(key, window_ms, limit))

  defp json?(conn), do: content_type(conn) =~ "application/json" and is_map(conn.body_params)
  defp form?(conn), do: content_type(conn) =~ "application/x-www-form-urlencoded"

  defp content_type(conn), do: conn |> get_req_header("content-type") |> List.first("") |> String.downcase()
end
