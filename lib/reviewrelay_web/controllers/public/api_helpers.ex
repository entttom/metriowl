defmodule ReviewRelayWeb.Public.APIHelpers do
  @moduledoc """
  Shared pieces of the machine endpoints of the Public area (`/api/v1/*`, `/api/mcp`, telemetry ingest).

  * Authentication goes through the Auth contract `ReviewRelay.Auth.ApiTokens.authenticate(headers, scope)`
    (`Authorization: Bearer rr_…` + `X-ReviewRelay-Tenant`). The module is replaceable through
    `ReviewRelay.Public.Contracts` so tests can run before the Auth area lands.
  * Bodies: these paths keep the raw body in `conn.assigns.raw_body` (`ReviewRelayWeb.RawBody`); when the parsers
    skipped the body (unknown content type) it is read here, bounded by `max` bytes.
  """
  import Plug.Conn
  import Phoenix.Controller, only: [json: 2]

  def authenticator, do: ReviewRelay.Public.Contracts.api_authenticator()

  @doc "`{:ok, %ReviewRelay.Actor{kind: :api_token}}` or `:error`."
  def authenticate(conn, scope) do
    case authenticator().authenticate(conn.req_headers, scope) do
      {:ok, %ReviewRelay.Actor{kind: :api_token, tenant_id: tenant_id} = actor} when is_binary(tenant_id) ->
        {:ok, actor}

      _ ->
        :error
    end
  end

  @doc "The 401 of `apiUnauthorized` (JSON, `WWW-Authenticate: Bearer` or the given challenge, no-store)."
  def unauthorized(conn, scope, challenge \\ "Bearer") do
    conn
    |> put_resp_header("www-authenticate", challenge)
    |> no_store()
    |> put_status(401)
    |> json(%{
      error: "unauthorized",
      detail: "A valid bearer token with scope #{scope} and X-ReviewRelay-Tenant header is required."
    })
    |> halt()
  end

  def no_store(conn), do: put_resp_header(conn, "cache-control", "no-store")

  @doc "JSON response with Cache-Control: no-store."
  def json_resp(conn, status, body), do: conn |> no_store() |> put_status(status) |> json(body)

  @doc "Lower-cased Content-Type header (\"\" when missing)."
  def content_type(conn), do: conn |> get_req_header("content-type") |> List.first("") |> String.downcase()

  @doc "Declared Content-Length (0 when missing or invalid)."
  def content_length(conn) do
    with [value | _] <- get_req_header(conn, "content-length"),
         {n, ""} <- Integer.parse(String.trim(value)) do
      n
    else
      _ -> 0
    end
  end

  @doc "Raw request body bounded by `max`: `{:ok, body, conn}` or `{:error, :too_large | term, conn}`."
  def raw_body(conn, max) do
    case conn.assigns[:raw_body] do
      body when is_binary(body) ->
        if byte_size(body) > max, do: {:error, :too_large, conn}, else: {:ok, body, conn}

      _ ->
        ReviewRelayWeb.Plugs.BodyLimit.read_limited_body(conn, max)
    end
  end

  @doc "Decoded JSON body bounded by `max`: `{:ok, term, conn}`, `{:error, :too_large, conn}` or `{:error, :invalid, conn}`."
  def json_body(conn, max) do
    case raw_body(conn, max) do
      {:ok, body, conn} ->
        case Jason.decode(body) do
          {:ok, value} -> {:ok, value, conn}
          _ -> {:error, :invalid, conn}
        end

      {:error, :too_large, conn} ->
        {:error, :too_large, conn}

      {:error, _reason, conn} ->
        {:error, :invalid, conn}
    end
  end

  @doc "Plain-text response with no-store."
  def text_resp(conn, status, text) do
    conn
    |> no_store()
    |> put_resp_content_type("text/plain")
    |> send_resp(status, text)
  end
end
