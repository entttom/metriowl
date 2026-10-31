defmodule ReviewRelayWeb.RawBody do
  @moduledoc """
  Keeps the raw request body for routes that verify signatures over it (Slack callbacks) or need the exact bytes
  (telemetry ingest, MCP). Available as `conn.assigns.raw_body` on those paths only.
  """

  @raw_paths ["/api/collaboration/slack/", "/api/telemetry/ingest/", "/api/mcp", "/api/v1/"]

  # Path-dependent caps for bodies without Content-Length (chunked); ReviewRelayWeb.Plugs.EarlyBodyLimit handles the rest.
  @small_paths ["/api/auth/", "/api/security/", "/api/server/security/", "/api/push/", "/api/offline/"]

  def read_body(conn, opts) do
    opts =
      if Enum.any?(@small_paths, &String.starts_with?(conn.request_path, &1)),
        do: Keyword.update(opts, :length, 64_000, &min(&1, 64_000)),
        else: opts

    case Plug.Conn.read_body(conn, opts) do
      {:ok, body, conn} -> {:ok, body, maybe_store(conn, body)}
      {:more, body, conn} -> {:more, body, maybe_store(conn, body)}
      other -> other
    end
  end

  defp maybe_store(conn, chunk) do
    if Enum.any?(@raw_paths, &String.starts_with?(conn.request_path, &1)) do
      Plug.Conn.assign(conn, :raw_body, (conn.assigns[:raw_body] || "") <> chunk)
    else
      conn
    end
  end
end
