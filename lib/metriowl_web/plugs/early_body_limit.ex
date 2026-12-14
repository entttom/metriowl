defmodule MetriOwlWeb.Plugs.EarlyBodyLimit do
  @moduledoc """
  Rejects oversized requests by Content-Length before `Plug.Parsers` reads them (413). Routes still apply their own,
  stricter limits (`MetriOwlWeb.Plugs.BodyLimit`). LiveView uploads go through the socket and are not affected.
  """
  import Plug.Conn

  @default 1_000_000
  @limits [
    {"/api/public/handoff/", 9_500_000},
    {"/api/telemetry/ingest/", 2_100_000},
    {"/api/collaboration/slack/", 300_000},
    {"/api/v0/support/", 10_000_000},
    {"/api/v1/support/attachments", 8_100_000},
    {"/api/v0/", 128_000},
    {"/api/oauth/", 16_000}
  ]

  def init(opts), do: opts

  def call(%Plug.Conn{method: method} = conn, _opts) when method in ["GET", "HEAD", "OPTIONS"], do: conn

  def call(conn, _opts) do
    max = limit(conn.request_path)

    case conn |> get_req_header("content-length") |> List.first() |> parse() do
      size when is_integer(size) and size > max ->
        conn |> put_resp_header("cache-control", "no-store") |> send_resp(413, "Payload too large") |> halt()

      _ ->
        conn
    end
  end

  def limit(path),
    do: Enum.find_value(@limits, @default, fn {prefix, max} -> String.starts_with?(path, prefix) && max end)

  defp parse(nil), do: nil

  defp parse(value) do
    case Integer.parse(value) do
      {n, ""} -> n
      _ -> nil
    end
  end
end
