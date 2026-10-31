defmodule ReviewRelayWeb.MCPController do
  @moduledoc """
  `POST /api/mcp` – Model Context Protocol over JSON-RPC 2.0 (port of `src/app/api/mcp/route.ts`).

  Order of checks: Content-Type JSON (else -32600), request ≤ 128 000 bytes (else -32002), parse (else -32700 with
  id null), then bearer authentication with the endpoint scope `analytics:read` (REST 401 shape). Protocol errors
  are HTTP 200. No batches, GET or SSE.

  Methods: `initialize` (protocol "2025-06-18"), `notifications/initialized` (204), `tools/list` (only tools the
  token can call), `tools/call` (unknown tool -32602, missing scope -32001 with `{requiredScopes, missingScopes}`,
  tool error -32000); anything else -32601.
  """
  use ReviewRelayWeb, :controller

  import ReviewRelayWeb.Public.APIHelpers

  alias ReviewRelay.Public.MCP

  @max_body 128_000
  @protocol_version "2025-06-18"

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

    case authenticate(conn, "analytics:read") do
      {:ok, actor} -> method(conn, rpc["method"], id, rpc["params"], actor)
      :error -> unauthorized(conn, "analytics:read")
    end
  end

  defp method(conn, "initialize", id, _params, _actor) do
    result(conn, id, %{
      protocolVersion: @protocol_version,
      capabilities: %{tools: %{}},
      serverInfo: %{name: "ReviewRelay", version: version()}
    })
  end

  defp method(conn, "notifications/initialized", _id, _params, _actor),
    do: conn |> no_store() |> send_resp(204, "")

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
        case MCP.call(name, args, actor) do
          {:ok, value} ->
            case Jason.encode(value) do
              {:ok, text} -> result(conn, id, %{content: [%{type: "text", text: text}], structuredContent: value})
              {:error, _} -> error(conn, id, -32_000, "Tool result could not be encoded")
            end

          {:error, message} ->
            error(conn, id, -32_000, message)
        end
    end
  end

  defp method(conn, _method, id, _params, _actor), do: error(conn, id, -32_601, "Method not found")

  defp version, do: :reviewrelay |> Application.spec(:vsn) |> to_string()

  defp result(conn, id, value), do: json_resp(conn, 200, %{jsonrpc: "2.0", id: id, result: value})

  defp error(conn, id, code, message, data \\ nil) do
    error = %{code: code, message: message}
    error = if is_nil(data), do: error, else: Map.put(error, :data, data)
    json_resp(conn, 200, %{jsonrpc: "2.0", id: id, error: error})
  end
end
