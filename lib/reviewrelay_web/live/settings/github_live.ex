defmodule ReviewRelayWeb.SettingsLive.Github do
  @moduledoc """
  GitHub page (port of `src/app/github/page.tsx`, `src/app/api/github-app/test/route.ts` and
  `src/app/api/github-app/remove/route.ts`): connection state, repository test (`test_repo`) and removal (`remove`).
  Registration and the manifest callback are plain HTTP (`ReviewRelayWeb.GithubAppController`).
  """
  use ReviewRelayWeb, :live_view

  alias ReviewRelay.Settings.GithubApp
  alias ReviewRelayWeb.Feedback

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(page_title: "GitHub") |> ReviewRelayWeb.StepUpGuard.assign_state() |> load() |> load_repos()}
  end

  # Repositories of the connected GitHub App for the picker of the repository test (loaded in the background).
  defp load_repos(%{assigns: %{config: nil}} = socket), do: assign(socket, repos: nil)

  defp load_repos(socket) do
    tenant_id = socket.assigns.current_actor.tenant_id

    assign_async(
      socket,
      :repos,
      fn ->
        with {:ok, repos} <- GithubApp.list_repositories(tenant_id), do: {:ok, %{repos: repos}}
      end,
      reset: true
    )
  end

  @impl true
  def handle_params(params, _url, socket), do: {:noreply, assign(socket, github_setup: params["github_setup"] == "1")}

  defp load(socket) do
    actor = socket.assigns.current_actor
    config = GithubApp.get_config(actor.tenant_id)

    assign(socket,
      config: config,
      install_url: GithubApp.install_url(config),
      summary: ReviewRelay.Onboarding.summary(actor.tenant_id, actor.user_id)
    )
  end

  @impl true
  def handle_event("test_repo", params, socket) do
    repo = String.trim(to_string(params["repo"] || ""))

    if repo == "" do
      {:noreply,
       Feedback.put_error_text(
         socket,
         {"Bitte ein Repository im Format owner/repository angeben.",
          "Please enter a repository in the format owner/repository."}
       )}
    else
      case GithubApp.verify_repo(socket.assigns.current_actor.tenant_id, repo) do
        {:ok, %{full_name: name, private?: private?}} ->
          {:noreply,
           Feedback.put_success(
             socket,
             {"GitHub App hat Zugriff auf #{name}#{if private?, do: " (privat)", else: ""}.",
              "The GitHub App has access to #{name}#{if private?, do: " (private)", else: ""}."}
           )}

        {:error, error} ->
          {:noreply, Feedback.put_error(socket, error)}
      end
    end
  end

  # Security review finding 4: creating the GitHub App needs a step-up window (the register link is a plain GET).
  def handle_event("confirm_step_up", params, socket) do
    ReviewRelayWeb.StepUpGuard.run(socket, params, fn socket -> {:noreply, socket} end)
  end

  def handle_event("repos_reload", _params, socket), do: {:noreply, load_repos(socket)}

  def handle_event("remove", _params, socket) do
    actor = socket.assigns.current_actor
    :ok = GithubApp.remove_config(actor.tenant_id, actor)

    {:noreply,
     socket
     |> Feedback.put_success(
       {"GitHub-App-Zugangsdaten wurden aus ReviewRelay entfernt.",
        "GitHub App credentials were removed from ReviewRelay."}
     )
     |> load()
     |> load_repos()}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title="GitHub"
      description={
        dgettext(
          "settings",
          "Connect ReviewRelay through a GitHub App to create issues from reviews – no personal tokens required."
        )
      }
    >
      <:actions>
        <.status_pill tone={if @config, do: "good", else: "neutral"}>
          {if @config, do: dgettext("settings", "Connected"), else: dgettext("settings", "Not configured")}
        </.status_pill>
      </:actions>

      <div :if={@github_setup && @config} class="notice good" role="status">
        <strong>{dgettext("settings", "GitHub installation completed")}</strong>
        <p>{dgettext("settings", "Test a repository below to confirm that ReviewRelay can access it.")}</p>
      </div>

      <.adm_section
        :if={!@config}
        id="github-setup"
        title={dgettext("settings", "Set up GitHub App")}
        description={
          dgettext(
            "settings",
            "ReviewRelay creates a dedicated GitHub App for this workspace using GitHub's App Manifest. The private key is transferred automatically and stored encrypted."
          )
        }
      >
        <ReviewRelayWeb.SetupGuide.github id="github-guide" />
        <.fact_list items={[
          {dgettext("settings", "Required permission"), "Issues: Read & Write"},
          {dgettext("settings", "Repository access"), dgettext("settings", "You choose during installation")}
        ]} />
        <form :if={!@step_up_active} id="github-step-up" phx-submit="confirm_step_up">
          <ReviewRelayWeb.SecurityComponents.step_up_fields actor={@current_actor} locale={@locale} active={false} />
          <button class="button secondary" type="submit">{dgettext("auth", "Confirm with password or 2FA code")}</button>
        </form>
        <:footer>
          <a :if={@step_up_active} class="button" href="/api/github-app/register">
            {dgettext("settings", "Create GitHub App")}
          </a>
        </:footer>
      </.adm_section>

      <%= if @config do %>
        <.adm_section
          id="github-app"
          title={@config.name || @config.slug}
          description={"#{if @config.owner_login, do: "#{@config.owner_login} · ", else: ""}github.com/apps/#{@config.slug}"}
        >
          <dl class="kv">
            <div style="display: contents">
              <dt>App ID</dt>
              <dd><span class="admMono">{@config.app_id}</span></dd>
            </div>
            <div style="display: contents">
              <dt>Slug</dt>
              <dd><span class="admMono">{@config.slug}</span></dd>
            </div>
            <div style="display: contents">
              <dt>{dgettext("settings", "Private key")}</dt>
              <dd>
                <.status_pill tone="good">{dgettext("settings", "Configured")}</.status_pill>
              </dd>
            </div>
          </dl>
          <:footer>
            <span class="admFootNote">
              {dgettext(
                "settings",
                "The private key is never shown in the browser; ReviewRelay uses short-lived installation tokens."
              )}
            </span>
            <a :if={@install_url} class="button secondary" href={@install_url}>{dgettext(
              "settings",
              "Manage repository access"
            )}</a>
            <a
              class="button secondary"
              href={"https://github.com/settings/apps/#{URI.encode_www_form(@config.slug)}"}
              target="_blank"
              rel="noopener noreferrer"
            >
              {dgettext("settings", "Open on GitHub")} <span aria-hidden="true">↗</span>
            </a>
          </:footer>
        </.adm_section>

        <form id="github-test" phx-submit="test_repo">
          <.adm_section
            id="github-test-section"
            title={dgettext("settings", "Test repository")}
            description={dgettext("settings", "Checks whether the GitHub App can access the repository and create issues.")}
          >
            <ReviewRelayWeb.SettingsComponents.repo_picker
              id="github-test-repo"
              name="repo"
              required
              label={dgettext("settings", "GitHub repository")}
              repos={@repos}
              reload="repos_reload"
              locale={@locale}
            />
            <:footer>
              <button class="button" type="submit" phx-disable-with="…">{dgettext("settings", "Test connection")}</button>
            </:footer>
          </.adm_section>
        </form>

        <.adm_section
          id="github-usage"
          title={dgettext("settings", "Use in ReviewRelay")}
          description={
            dgettext(
              "settings",
              "Assign a GitHub repository to each app under Apps. Development escalations and issue integrations then use this GitHub App automatically."
            )
          }
        >
          <:action>
            <.link class="button secondary" navigate="/apps">{dgettext("settings", "Configure apps")}</.link>
          </:action>
          <ReviewRelayWeb.SetupGuide.github id="github-guide" />
        </.adm_section>

        <.adm_section id="github-danger" tone="danger" title={dgettext("settings", "Danger zone")}>
          <div class="admDangerRow">
            <div>
              <strong>{dgettext("settings", "Remove connection from ReviewRelay")}</strong>
              <p>
                {dgettext(
                  "settings",
                  "Deletes the stored credentials. The GitHub App itself stays on GitHub and may need to be deleted there separately."
                )}
              </p>
            </div>
            <button
              class="button danger"
              type="button"
              phx-click="remove"
              data-confirm={
                dgettext(
                  "settings",
                  "Really remove the GitHub App credentials from ReviewRelay? Issue creation will stop working."
                )
              }
            >
              {dgettext("settings", "Remove connection")}
            </button>
          </div>
        </.adm_section>
      <% end %>
    </Layouts.settings>
    """
  end
end
