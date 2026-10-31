defmodule ReviewRelayWeb.AuthCookies do
  @moduledoc """
  Auth cookies besides the session (`setAuthCookie` of `src/lib/auth.ts`).

  * OIDC state (`reviewrelay_oidc_state`, 10 minutes): binds the identity-provider round trip to this browser (login
    CSRF). Over HTTPS it is `__Host-reviewrelay_oidc_state` (Secure, Path=/, no Domain); on plain HTTP it keeps the
    narrow path `/api/auth/oidc`. A bare-named leftover is expired over HTTPS.
  * The pending MFA login lives inside the encrypted session cookie (`__Host-reviewrelay_session` over HTTPS) under
    `"rr_login_pending"`, so it follows the same rule; starting a session drops it.

  HTTPS is decided like the session cookie (`ReviewRelayWeb.SessionConfig.secure?/0`).
  """
  import Plug.Conn

  @oidc "reviewrelay_oidc_state"
  @oidc_seconds 10 * 60
  @pending_key "rr_login_pending"

  def pending_key, do: @pending_key

  def oidc_cookie_name(https \\ ReviewRelayWeb.SessionConfig.secure?()),
    do: if(https, do: "__Host-" <> @oidc, else: @oidc)

  def oidc_cookie_options(https, clear \\ false) do
    [
      http_only: true,
      same_site: "Lax",
      secure: https,
      path: if(https, do: "/", else: "/api/auth/oidc"),
      max_age: if(clear, do: 0, else: @oidc_seconds)
    ]
  end

  @doc "Sets (value) or clears (nil) the OIDC state cookie."
  def put_oidc_state(conn, value) do
    https = ReviewRelayWeb.SessionConfig.secure?()

    conn =
      if value,
        do: put_resp_cookie(conn, oidc_cookie_name(https), value, oidc_cookie_options(https)),
        else: delete_resp_cookie(conn, oidc_cookie_name(https), oidc_cookie_options(https, true))

    if https,
      do: delete_resp_cookie(conn, @oidc, Keyword.put(oidc_cookie_options(false, true), :path, "/api/auth/oidc")),
      else: conn
  end

  def oidc_state(conn) do
    conn = fetch_cookies(conn)
    conn.cookies[oidc_cookie_name()] || ""
  end

  @doc "Stores the signed pending-login token in the session."
  def put_pending_login(conn, token), do: put_session(conn, @pending_key, token)
  def pending_login(conn), do: get_session(conn, @pending_key)
  def clear_pending_login(conn), do: delete_session(conn, @pending_key)
end
