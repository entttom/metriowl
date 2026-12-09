defmodule MetriOwlWeb.Plugs.IngestCORS do
  @moduledoc """
  CORS for the Aptabase-compatible product analytics endpoints (`/api/v0/*`), so the Aptabase web SDK (browsers,
  browser extensions, Electron renderers) can send events and read feature flags.

  Plugged into the endpoint **before** `EarlyBodyLimit` and `MachineRateLimit`, so 413 and 429 answers carry the
  headers too (a browser would otherwise report an opaque network error). Every origin is allowed: the endpoints
  accept only the public app key, never cookies or a session (`Access-Control-Allow-Credentials` is not sent), so a
  foreign page gains nothing it could not do with `curl`. A preflight (`OPTIONS`) is answered with 204 at once.
  """
  import Plug.Conn

  @prefix "/api/v0/"
  @support "/api/v0/support/"

  def init(opts), do: opts

  # The support app endpoints carry a secret header and need no browser access: no CORS headers there.
  def call(%Plug.Conn{request_path: @support <> _} = conn, _opts), do: conn

  def call(%Plug.Conn{request_path: @prefix <> _} = conn, _opts) do
    conn =
      conn
      |> put_resp_header("access-control-allow-origin", "*")
      |> put_resp_header("access-control-expose-headers", "retry-after")
      |> put_resp_header("vary", "Origin")

    if conn.method == "OPTIONS" do
      conn
      |> put_resp_header("access-control-allow-methods", "GET, POST, OPTIONS")
      |> put_resp_header("access-control-allow-headers", "App-Key, Content-Type")
      |> put_resp_header("access-control-max-age", "86400")
      |> put_resp_header("cache-control", "no-store")
      |> send_resp(204, "")
      |> halt()
    else
      conn
    end
  end

  def call(conn, _opts), do: conn
end
