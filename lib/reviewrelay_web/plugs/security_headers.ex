defmodule ReviewRelayWeb.Plugs.SecurityHeaders do
  @moduledoc """
  Security headers of `next.config.mjs` and the nonce-based page CSP of `src/proxy.ts`.

  * every response: nosniff, X-Frame-Options DENY, Referrer-Policy, Permissions-Policy, COOP and the baseline CSP
  * HTML pages (`csp: :page`): a fresh 18-byte nonce per request (`conn.assigns.csp_nonce`) and the strict
    `script-src 'self' 'nonce-…' 'strict-dynamic'` policy. LiveView needs `connect-src` for its websocket.
  * REVIEWRELAY_CSP=off disables the page CSP (the baseline CSP stays).
  """
  import Plug.Conn

  @baseline "base-uri 'self'; object-src 'none'; frame-ancestors 'none'; form-action 'self'"

  def init(opts), do: Keyword.get(opts, :csp, :baseline)

  def call(conn, mode) do
    nonce = Base.encode64(:crypto.strong_rand_bytes(18))

    conn
    |> assign(:csp_nonce, nonce)
    |> put_resp_header("x-content-type-options", "nosniff")
    |> put_resp_header("x-frame-options", "DENY")
    |> put_resp_header("referrer-policy", "strict-origin-when-cross-origin")
    |> put_resp_header("permissions-policy", "camera=(), microphone=(), geolocation=(), payment=(), usb=()")
    |> put_resp_header("cross-origin-opener-policy", "same-origin-allow-popups")
    |> put_resp_header("content-security-policy", policy(mode, nonce, conn))
  end

  def baseline, do: @baseline

  defp policy(:page, nonce, conn) do
    if csp_disabled?() do
      @baseline
    else
      ws = websocket_origin(conn)

      [
        "default-src 'self'",
        "script-src 'self' 'nonce-#{nonce}' 'strict-dynamic'",
        "style-src 'self' 'unsafe-inline'",
        "img-src 'self' data: blob:",
        "font-src 'self'",
        "connect-src 'self' #{ws}",
        "worker-src 'self'",
        "manifest-src 'self'",
        "frame-src 'none'",
        "object-src 'none'",
        "base-uri 'self'",
        "form-action 'self'",
        "frame-ancestors 'none'"
      ]
      |> Enum.join("; ")
    end
  end

  defp policy(_mode, _nonce, _conn), do: @baseline

  defp websocket_origin(conn) do
    host = ReviewRelayWeb.RequestInfo.host(conn)
    if ReviewRelayWeb.RequestInfo.https?(conn), do: "wss://#{host}", else: "ws://#{host}"
  end

  defp csp_disabled? do
    String.downcase(String.trim(ReviewRelay.Env.app_env("CSP", ""))) in ["0", "off", "false", "no", "disabled"]
  end
end
