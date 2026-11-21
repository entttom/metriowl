defmodule ReviewRelayWeb.RawBody do
  @moduledoc """
  Body reader of `Plug.Parsers`: keeps the raw request body for routes that verify signatures over it (Slack
  callbacks) or need the exact bytes (telemetry ingest, MCP), available as `conn.assigns.raw_body` on those paths.

  It also caps how much is read per path (security review finding 14): `ReviewRelayWeb.Plugs.EarlyBodyLimit` rejects
  oversized requests by Content-Length, but chunked bodies have none, so every read is bounded by the same per-path
  limit (`EarlyBodyLimit.limit/1`: 1 MB by default, larger only for the support hand-off and telemetry ingest) and by
  64 KB on the sign-in and security endpoints. Multipart bodies get the same limit (`ReviewRelayWeb.LimitedMultipart`).
  """

  alias ReviewRelayWeb.Plugs.EarlyBodyLimit

  @raw_paths ["/api/collaboration/slack/", "/api/telemetry/ingest/", "/api/mcp", "/api/v1/", "/api/v0/"]

  @small_paths ["/api/auth/", "/api/security/", "/api/server/security/", "/api/push/", "/api/offline/"]

  def read_body(conn, opts) do
    opts = Keyword.update(opts, :length, limit(conn.request_path), &min(&1, limit(conn.request_path)))

    case Plug.Conn.read_body(conn, opts) do
      {:ok, body, conn} -> {:ok, body, maybe_store(conn, body)}
      {:more, body, conn} -> {:more, body, maybe_store(conn, body)}
      other -> other
    end
  end

  @doc "Upper bound for the request body of a path."
  def limit(path) do
    if Enum.any?(@small_paths, &String.starts_with?(path, &1)),
      do: 64_000,
      else: EarlyBodyLimit.limit(path)
  end

  defp maybe_store(conn, chunk) do
    if Enum.any?(@raw_paths, &String.starts_with?(conn.request_path, &1)) do
      Plug.Conn.assign(conn, :raw_body, (conn.assigns[:raw_body] || "") <> chunk)
    else
      conn
    end
  end
end
