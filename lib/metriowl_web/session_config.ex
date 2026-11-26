defmodule MetriOwlWeb.SessionConfig do
  @moduledoc """
  Session cookie options. Over HTTPS (METRIOWL_BASE_URL with https, or `secure_cookies: true`) the cookie is
  `__Host-metriowl_session` (Secure, Path=/, no Domain); otherwise `metriowl_session` for plain-HTTP development.
  The cookie is signed and encrypted, HttpOnly and SameSite=Lax.
  """

  def options do
    secure = secure?()

    [
      store: :cookie,
      key: if(secure, do: "__Host-metriowl_session", else: "metriowl_session"),
      signing_salt: "mo-session-sign",
      encryption_salt: "mo-session-enc",
      same_site: "Lax",
      http_only: true,
      secure: secure,
      path: "/",
      max_age: MetriOwl.Auth.Session.session_seconds()
    ]
  end

  def secure? do
    case Application.get_env(:metriowl, :secure_cookies) do
      value when is_boolean(value) -> value
      _ -> String.starts_with?(MetriOwl.Env.app_env("BASE_URL", ""), "https://")
    end
  end
end

defmodule MetriOwlWeb.Plugs.Session do
  @moduledoc """
  Plug.Session with the runtime options of `MetriOwlWeb.SessionConfig`, fetched right away: the pipelines read the
  session next (flash, locale, current actor).
  """
  def init(_opts), do: :runtime

  def call(conn, :runtime) do
    conn
    |> Plug.Session.call(Plug.Session.init(MetriOwlWeb.SessionConfig.options()))
    |> Plug.Conn.fetch_session()
  end
end
