defmodule MetriOwlWeb.SettingsLive.GithubAccountComponent do
  @moduledoc """
  The member's own GitHub account (change `add-github-issues-inbox`): shows the connection, connects
  (`/api/github-app/oauth/start`) and disconnects. Rendered on the personal page `/security` when the workspace has a
  GitHub App; members answer GitHub conversations of the support inbox under this account.

      <.live_component module={MetriOwlWeb.SettingsLive.GithubAccountComponent} id="github-account"
        current_actor={@current_actor} locale={@locale} return_to="/security" />
  """
  use MetriOwlWeb, :live_component

  alias MetriOwl.Settings.{GithubApp, GithubUserAuth}

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)
    {:ok, load(socket)}
  end

  defp load(socket) do
    actor = socket.assigns.current_actor
    config = GithubApp.get_config(actor.tenant_id)

    assign(socket,
      app?: not is_nil(config),
      ready?: not is_nil(config) and is_binary(config.client_secret_encrypted),
      connection: GithubUserAuth.connection(actor.tenant_id, actor.user_id)
    )
  end

  @impl true
  def handle_event("disconnect", _params, socket) do
    :ok = GithubUserAuth.disconnect(socket.assigns.current_actor)
    socket = MetriOwlWeb.Feedback.put_success(socket, {"GitHub-Konto getrennt.", "GitHub account disconnected."})
    {:noreply, load(socket)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id}>
      <.adm_section
        :if={@app?}
        id={"#{@id}-section"}
        title={dgettext("settings", "GitHub account")}
        description={
          dgettext(
            "settings",
            "Replies to GitHub issues in the support inbox appear under your own GitHub name. MetriOwl may only write to issues of the repositories the GitHub App can reach."
          )
        }
      >
        <:status>
          <.status_pill tone={if @connection, do: "good", else: "neutral"}>
            {if @connection, do: dgettext("settings", "Connected"), else: dgettext("settings", "Not connected")}
          </.status_pill>
        </:status>
        <p :if={@connection}>
          {dgettext("settings", "Connected as")} <strong>@{@connection.github_login}</strong>
        </p>
        <p :if={!@connection and !@ready?} class="muted">
          {dgettext("settings", "An admin still has to finish the GitHub App setup (client secret) on the GitHub page.")}
        </p>
        <div class="admRowActions">
          <a
            :if={!@connection and @ready?}
            class="button"
            href={"/api/github-app/oauth/start?" <> URI.encode_query(%{"return_to" => @return_to})}
          >
            {dgettext("settings", "Connect GitHub")}
          </a>
          <button
            :if={@connection}
            type="button"
            class="button danger"
            phx-click="disconnect"
            phx-target={@myself}
            data-confirm={
              dgettext("settings", "Disconnect GitHub? You can no longer answer GitHub issues until you connect again.")
            }
          >
            {dgettext("settings", "Disconnect")}
          </button>
        </div>
      </.adm_section>
    </div>
    """
  end
end
