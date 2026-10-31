defmodule ReviewRelayWeb.Plugs.StaticHeaders do
  @moduledoc """
  Security headers for files served by `Plug.Static` (baseline CSP; `/offline.html` gets its own policy, as in
  `next.config.mjs`). Pages and API responses overwrite these later in their pipelines.
  """
  import Plug.Conn

  @offline_csp "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; object-src 'none'; base-uri 'self'; form-action 'self'; frame-ancestors 'none'"

  def init(opts), do: opts

  def call(conn, _opts) do
    conn
    |> put_resp_header("x-content-type-options", "nosniff")
    |> put_resp_header("x-frame-options", "DENY")
    |> put_resp_header("referrer-policy", "strict-origin-when-cross-origin")
    |> put_resp_header("permissions-policy", "camera=(), microphone=(), geolocation=(), payment=(), usb=()")
    |> put_resp_header("cross-origin-opener-policy", "same-origin-allow-popups")
    |> put_resp_header(
      "content-security-policy",
      if(conn.request_path == "/offline.html", do: @offline_csp, else: ReviewRelayWeb.Plugs.SecurityHeaders.baseline())
    )
    |> then(fn conn ->
      if conn.request_path == "/sw.js",
        do: register_before_send(conn, &put_resp_header(&1, "cache-control", "no-cache")),
        else: conn
    end)
  end
end
