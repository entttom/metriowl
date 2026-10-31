defmodule ReviewRelayWeb.CollaborationHTML do
  @moduledoc "Minimal standalone pages of the collaboration action links (confirmation and result)."
  use ReviewRelayWeb, :html

  def confirm(assigns) do
    ~H"""
    <!doctype html>
    <html lang={@locale}>
      <head>
        <meta charset="utf-8" />
        <meta name="robots" content="noindex" />
        <title>{tr(@locale, "Aktion bestätigen", "Confirm action")}</title>
        <style>
          body{font-family:system-ui;max-width:700px;margin:60px auto;padding:0 20px}button{font:inherit;padding:10px 16px}a{display:inline-block;margin-top:20px}
        </style>
      </head>
      <body>
        <h1>{tr(@locale, "Aktion bestätigen", "Confirm action")}</h1>
        <p>{@label}?</p>
        <form method="post" action="/api/collaboration/action">
          <input type="hidden" name="token" value={@token} />
          <input type="hidden" name="action" value={@action} />
          <button type="submit">{tr(@locale, "Bestätigen", "Confirm")}</button>
        </form>
        <a href="/reviews">{tr(@locale, "Abbrechen", "Cancel")}</a>
      </body>
    </html>
    """
  end

  def message(assigns) do
    ~H"""
    <!doctype html>
    <html lang={@locale}>
      <head>
        <meta charset="utf-8" />
        <meta name="robots" content="noindex" />
        <title>{@title}</title>
        <style>
          body{font-family:system-ui;max-width:700px;margin:60px auto;padding:0 20px}a{display:inline-block;margin-top:20px}
        </style>
      </head>
      <body>
        <h1>{@title}</h1>
        <p>{@body}</p>
        <a href="/reviews">{tr(@locale, "ReviewRelay öffnen", "Open ReviewRelay")}</a>
      </body>
    </html>
    """
  end

  defp tr(locale, de, en), do: ReviewRelayWeb.I18n.tr(locale, de, en)
end
