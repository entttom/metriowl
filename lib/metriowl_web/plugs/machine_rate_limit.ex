defmodule MetriOwlWeb.Plugs.MachineRateLimit do
  @moduledoc """
  Rate limits of the machine endpoints (security review finding 6). Plugged into the endpoint before `Plug.Parsers`,
  so they apply before any body is parsed and before a credential is checked.

  * REST v1, MCP and telemetry ingest: per client IP and per presented credential (bearer token or
    `X-MetriOwl-Secret`, keyed by its sha256), so one leaked or brute-forced token cannot exhaust the server and
    one address cannot try many tokens.
  * Slack callbacks: per tenant and channel path (Slack sends from shared addresses for every workspace).
  * Product analytics ingestion (`/api/v0/`): per client IP and per `App-Key` (keyed by its sha256).

  Defaults per minute: 300 per IP, 120 per credential, 300 per Slack channel, 600 per IP and 6000 per app key for
  analytics ingestion. Over the limit: 429 with
  `Retry-After` and `{"error":"rate_limited"}` (plain text "Too many requests" for telemetry ingest, whose errors
  are plain text). Limits can be overridden with `config :metriowl, MetriOwlWeb.Plugs.MachineRateLimit,
  ip: n, credential: n, slack: n, ingest_ip: n, ingest_key: n, window_ms: n`.
  """
  import Plug.Conn

  alias MetriOwl.MachineRateLimit

  @defaults [ip: 300, credential: 120, slack: 300, ingest_ip: 600, ingest_key: 6000, window_ms: 60_000]
  @prefixes [
    "/api/v1/",
    "/api/mcp",
    "/api/oauth/",
    "/api/telemetry/ingest/",
    "/api/collaboration/slack/",
    "/api/v0/"
  ]

  def init(opts), do: opts

  def call(conn, _opts) do
    if Enum.any?(@prefixes, &String.starts_with?(conn.request_path, &1)) do
      limits = Keyword.merge(@defaults, Application.get_env(:metriowl, __MODULE__, []))

      case Enum.find_value(keys(conn, limits), &deny(&1, limits[:window_ms])) do
        nil -> conn
        retry_after_ms -> too_many(conn, retry_after_ms)
      end
    else
      conn
    end
  end

  defp keys(%Plug.Conn{request_path: "/api/collaboration/slack/" <> rest}, limits),
    do: [{"slack:" <> rest, limits[:slack]}]

  # Product analytics ingestion: many devices share one carrier-grade NAT address, so the per-IP limit is higher;
  # the public app key is limited separately (its digest, never the key).
  defp keys(%Plug.Conn{request_path: "/api/v0/" <> _} = conn, limits) do
    ip = MetriOwl.Auth.ClientIP.from_conn(conn) || "unknown"
    ip_key = {"ingest_ip:" <> ip, limits[:ingest_ip]}

    case conn |> get_req_header("app-key") |> List.first("") |> String.trim() do
      "" -> [ip_key]
      key -> [ip_key, {"ingest_key:" <> MetriOwl.Crypto.sha256_hex(String.upcase(key)), limits[:ingest_key]}]
    end
  end

  defp keys(conn, limits) do
    ip = MetriOwl.Auth.ClientIP.from_conn(conn) || "unknown"
    ip_key = {"ip:" <> ip, limits[:ip]}

    case credential(conn) do
      nil -> [ip_key]
      credential -> [ip_key, {"credential:" <> MetriOwl.Crypto.sha256_hex(credential), limits[:credential]}]
    end
  end

  defp deny({key, limit}, window_ms) do
    case MachineRateLimit.hit("machine:" <> key, window_ms, limit) do
      {:allow, _count} -> nil
      {:deny, retry_after_ms} -> max(retry_after_ms, 1)
    end
  end

  defp credential(conn) do
    auth = conn |> get_req_header("authorization") |> List.first("") |> String.trim()

    cond do
      String.starts_with?(String.downcase(auth), "bearer ") and byte_size(auth) > 7 ->
        auth |> binary_part(7, byte_size(auth) - 7) |> String.trim()

      (secret = conn |> get_req_header("x-metriowl-secret") |> List.first("")) != "" ->
        secret

      true ->
        nil
    end
  end

  defp too_many(conn, retry_after_ms) do
    # Observability hook (product analytics counts rejections per app key); the key value never leaves the process.
    :telemetry.execute([:metriowl, :machine_rate_limit, :rejected], %{count: 1}, %{
      path: conn.request_path,
      app_key: conn |> get_req_header("app-key") |> List.first("")
    })

    conn =
      conn
      |> put_resp_header("retry-after", Integer.to_string(div(retry_after_ms + 999, 1000)))
      |> put_resp_header("cache-control", "no-store")

    if String.starts_with?(conn.request_path, "/api/telemetry/ingest/") do
      conn |> put_resp_content_type("text/plain") |> send_resp(429, "Too many requests") |> halt()
    else
      conn
      |> put_resp_content_type("application/json")
      |> send_resp(429, Jason.encode!(%{error: "rate_limited"}))
      |> halt()
    end
  end
end
