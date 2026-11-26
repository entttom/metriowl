defmodule MetriOwlWeb.Plugs.Locale do
  @moduledoc """
  UI language from the `metriowl_locale` cookie (default German, like the Node.js version), theme from
  `metriowl_theme`. Both are copied into the session so LiveViews see them on mount.
  """
  import Plug.Conn

  def init(opts), do: opts

  def call(conn, _opts) do
    conn = fetch_cookies(conn)
    locale = if conn.cookies["metriowl_locale"] == "en", do: "en", else: "de"

    theme =
      if conn.cookies["metriowl_theme"] in ["light", "dark"], do: conn.cookies["metriowl_theme"], else: "system"

    Gettext.put_locale(MetriOwlWeb.Gettext, locale)

    conn
    |> assign(:locale, locale)
    |> assign(:theme, theme)
    |> then(fn conn ->
      if conn.private[:plug_session_fetch] == :done or Map.has_key?(conn.private, :plug_session) do
        conn |> put_session("locale", locale) |> put_session("theme", theme)
      else
        conn
      end
    end)
  end
end
