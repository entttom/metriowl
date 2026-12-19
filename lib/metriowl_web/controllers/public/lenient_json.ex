defmodule MetriOwlWeb.Public.LenientJSON do
  @moduledoc """
  Drop-in replacement for the `:json` parser of `Plug.Parsers` (requested from the foundation, see PORTING.md).

  `Plug.Parsers.JSON` raises `Plug.Parsers.ParseError` (→ generic 400 page) for malformed JSON before any
  controller runs. The machine endpoints of the Public area must answer in their own shape instead: MCP with the
  JSON-RPC error -32700 (HTTP 200), `/api/v1/*` with `{"error":"invalid_json"}`, telemetry ingest with
  "Bad request". On those paths this parser lets the request through with empty params; the controllers decode
  the raw body themselves and see the syntax error. Every other path behaves exactly like `Plug.Parsers.JSON`.

      plug Plug.Parsers,
        parsers: [:urlencoded, :multipart, MetriOwlWeb.Public.LenientJSON],
        json_decoder: Phoenix.json_library(), ...
  """
  @behaviour Plug.Parsers

  @lenient_prefixes ["/api/mcp", "/api/v1/", "/api/telemetry/ingest/", "/api/v0/"]

  # Read and decoded by the controller only after the ingest secret (telemetry) or the analytics app key (`/api/v0/`)
  # was verified (security review finding 6).
  # The GitHub webhook reads its body itself after the tenant check, to verify the signature over the exact bytes
  # (change add-github-issues-inbox).
  @unparsed_prefixes ["/api/telemetry/ingest/", "/api/v0/", "/api/github-app/webhook/"]

  @impl true
  def init(opts), do: Plug.Parsers.JSON.init(opts)

  @impl true
  def parse(conn, type, subtype, headers, opts) do
    if Enum.any?(@unparsed_prefixes, &String.starts_with?(conn.request_path, &1)),
      do: {:next, conn},
      else: Plug.Parsers.JSON.parse(conn, type, subtype, headers, opts)
  rescue
    error in Plug.Parsers.ParseError ->
      if lenient?(conn.request_path), do: {:ok, %{}, conn}, else: reraise(error, __STACKTRACE__)
  end

  @doc "True for the paths whose controllers handle malformed JSON themselves."
  def lenient?(path), do: Enum.any?(@lenient_prefixes, &String.starts_with?(path, &1))
end
