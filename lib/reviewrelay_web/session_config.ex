defmodule ReviewRelayWeb.SessionConfig do
  @moduledoc """
  Session cookie options. Over HTTPS (REVIEWRELAY_BASE_URL with https, or `secure_cookies: true`) the cookie is
  `__Host-reviewrelay_session` (Secure, Path=/, no Domain); otherwise `reviewrelay_session` for plain-HTTP development.
  The cookie is signed and encrypted, HttpOnly and SameSite=Lax.
  """

  def options do
    secure = secure?()

    [
      store: :cookie,
      key: if(secure, do: "__Host-reviewrelay_session", else: "reviewrelay_session"),
      signing_salt: "rr-session-sign",
      encryption_salt: "rr-session-enc",
      same_site: "Lax",
      http_only: true,
      secure: secure,
      path: "/",
      max_age: ReviewRelay.Auth.Session.session_seconds()
    ]
  end

  def secure? do
    case Application.get_env(:reviewrelay, :secure_cookies) do
      value when is_boolean(value) -> value
      _ -> String.starts_with?(ReviewRelay.Env.app_env("BASE_URL", ""), "https://")
    end
  end
end

defmodule ReviewRelayWeb.Plugs.Session do
  @moduledoc """
  Plug.Session with the runtime options of `ReviewRelayWeb.SessionConfig`, fetched right away: the pipelines read the
  session next (flash, locale, current actor).
  """
  def init(_opts), do: :runtime

  def call(conn, :runtime) do
    conn
    |> Plug.Session.call(Plug.Session.init(ReviewRelayWeb.SessionConfig.options()))
    |> Plug.Conn.fetch_session()
  end
end
