defmodule ReviewRelayWeb.GithubAppHTML do
  @moduledoc "Auto-submitting GitHub App manifest form (own CSP with nonce, see `ReviewRelayWeb.GithubAppController`)."
  use Phoenix.Component

  attr :action, :string, required: true
  attr :manifest, :string, required: true
  attr :nonce, :string, required: true

  def register(assigns) do
    ~H"""
    <!doctype html>
    <html>
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width,initial-scale=1" />
        <title>GitHub App</title>
      </head>
      <body>
        <form id="github-app-manifest" method="post" action={@action}>
          <input type="hidden" name="manifest" value={@manifest} />
          <button type="submit">Weiter zu GitHub</button>
        </form>
        <script nonce={@nonce}>
          document.getElementById('github-app-manifest').submit();
        </script>
      </body>
    </html>
    """
  end
end
