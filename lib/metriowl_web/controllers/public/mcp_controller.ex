defmodule MetriOwlWeb.MCPController do
  @moduledoc """
  `POST /api/mcp` – Model Context Protocol over JSON-RPC 2.0, Streamable HTTP transport without sessions
  (originally a port of `src/app/api/mcp/route.ts`).

  Order of checks: Content-Type JSON (else -32600), request ≤ 128 000 bytes (else -32002), parse (else -32700 with
  id null), then bearer authentication with the endpoint scope `analytics:read`: an access token of a connected app
  (`MetriOwl.Auth.OAuth`) or an API token with `X-MetriOwl-Tenant`. The 401 has the REST shape and
  `WWW-Authenticate: Bearer resource_metadata="…"` (RFC 9728), so clients find the sign-in. Protocol errors
  are HTTP 200. Every answer is a single JSON response; no batches and no SSE: `GET` (server stream) and `DELETE`
  (session end) answer 405 with `Allow: POST`, as the transport specifies for servers without them.

  Methods: `initialize` (protocol "2025-06-18"), `ping` (empty result), notifications (`notifications/*`, 202 without
  body), `tools/list` (only tools the token can call), `tools/call` (unknown tool -32602, missing scope -32001 with
  `{requiredScopes, missingScopes}`); anything else -32601. A tool that runs but fails answers a regular result with
  `isError: true` and the message as text, so the calling model can read it. An image is a single content block
  `{type: "image", data: <Base64>, mimeType}` without `structuredContent`.
  """
  use MetriOwlWeb, :controller

  import MetriOwlWeb.Public.APIHelpers

  alias MetriOwl.Auth.OAuth
  alias MetriOwl.Public.MCP

  @max_body 128_000
  @protocol_version "2025-06-18"

  @doc "`GET` and `DELETE /api/mcp`: no server stream and no sessions."
  def method_not_allowed(conn, _params) do
    conn
    |> put_resp_header("allow", "POST")
    |> no_store()
    |> send_resp(405, "")
  end

  def handle(conn, _params) do
    cond do
      not String.contains?(content_type(conn), "application/json") ->
        error(conn, nil, -32_600, "Content-Type application/json is required")

      content_length(conn) > @max_body ->
        error(conn, nil, -32_002, "Request payload is too large")

      true ->
        case json_body(conn, @max_body) do
          {:ok, rpc, conn} -> dispatch(conn, rpc)
          {:error, :too_large, conn} -> error(conn, nil, -32_002, "Request payload is too large")
          {:error, _reason, conn} -> error(conn, nil, -32_700, "Parse error")
        end
    end
  end

  defp dispatch(conn, rpc) do
    rpc = if is_map(rpc), do: rpc, else: %{}
    id = Map.get(rpc, "id")

    case authenticate_mcp(conn) do
      {:ok, actor} -> method(conn, rpc["method"], id, rpc["params"], actor)
      :error -> unauthorized(conn, "analytics:read", challenge())
    end
  end

  # An access token of a connected app (OAuth, `MetriOwl.Auth.OAuth`) or an API token with X-MetriOwl-Tenant.
  # Both end up as an api_token actor; the endpoint scope analytics:read applies to both. The prefix only says what
  # is tried first: an API token is random text after `mo_` and may start like another kind of credential.
  defp authenticate_mcp(conn) do
    with "mo_mcp_at_" <> _ = token <- bearer(conn),
         {:ok, actor} <- OAuth.verify_access_token(token, MetriOwl.Auth.ClientIP.from_conn(conn)),
         true <- "analytics:read" in actor.scopes do
      {:ok, actor}
    else
      _ -> authenticate_api_token(conn)
    end
  end

  # Device sessions of the MetriOwl apps (`label: "app:…"`) are bound to the REST API.
  defp authenticate_api_token(conn) do
    case authenticate(conn, "analytics:read") do
      {:ok, %{label: "app:" <> _}} -> :error
      result -> result
    end
  end

  defp bearer(conn) do
    with [value | _] <- get_req_header(conn, "authorization"),
         [_, token] <- Regex.run(~r/^Bearer\s+(\S+)\s*$/i, value) do
      token
    else
      _ -> nil
    end
  end

  # RFC 9728 §5.1: tells an MCP client without a token where to sign in.
  defp challenge, do: ~s(Bearer resource_metadata="#{OAuth.resource_metadata_url()}")

  defp method(conn, "initialize", id, _params, _actor) do
    result(conn, id, %{
      protocolVersion: @protocol_version,
      capabilities: %{tools: %{}},
      serverInfo: %{name: "MetriOwl", version: version()}
    })
  end

  defp method(conn, "ping", id, _params, _actor), do: result(conn, id, %{})

  defp method(conn, "notifications/" <> _, _id, _params, _actor), do: conn |> no_store() |> send_resp(202, "")

  defp method(conn, "tools/list", id, _params, actor), do: result(conn, id, %{tools: MCP.list_tools(actor)})

  defp method(conn, "tools/call", id, params, actor) do
    params = if is_map(params), do: params, else: %{}
    name = to_string(params["name"] || "")
    args = params["arguments"] || %{}

    cond do
      not MCP.known_tool?(name) ->
        error(conn, id, -32_602, "Unknown tool")

      (missing = MCP.missing_scopes(name, actor)) != [] ->
        error(conn, id, -32_001, "#{Enum.join(missing, " and ")} scope required", %{
          requiredScopes: MCP.required_scopes(name),
          missingScopes: missing
        })

      true ->
        conn = if MCP.read_only?(name), do: conn, else: MetriOwlWeb.Plugs.MachineRateLimit.check_write(conn)
        if conn.halted, do: conn, else: call_tool(conn, id, name, args, actor)
    end
  end

  defp method(conn, _method, id, _params, _actor), do: error(conn, id, -32_601, "Method not found")

  defp call_tool(conn, id, name, args, actor) do
    case MCP.call(name, args, actor) do
      {:ok, value} ->
        case Jason.encode(value) do
          {:ok, text} ->
            result(conn, id, %{content: [%{type: "text", text: text}], structuredContent: structured(value, text)})

          {:error, _} ->
            error(conn, id, -32_000, "Tool result could not be encoded")
        end

      {:image, type, data} ->
        result(conn, id, %{content: [%{type: "image", data: Base.encode64(data), mimeType: type}]})

      {:error, message} ->
        result(conn, id, %{content: [%{type: "text", text: message}], isError: true})
    end
  end

  # MCP requires `structuredContent` to be a JSON object; strict clients reject the whole result otherwise. Lists and
  # `null` are wrapped like the results of the operation tools (`data`); the text content keeps the plain result.
  defp structured(value, "{" <> _), do: value
  defp structured(value, _text), do: %{data: value}

  defp version, do: :metriowl |> Application.spec(:vsn) |> to_string()

  defp result(conn, id, value), do: json_resp(conn, 200, %{jsonrpc: "2.0", id: id, result: value})

  defp error(conn, id, code, message, data \\ nil) do
    error = %{code: code, message: message}
    error = if is_nil(data), do: error, else: Map.put(error, :data, data)
    json_resp(conn, 200, %{jsonrpc: "2.0", id: id, error: error})
  end
end
