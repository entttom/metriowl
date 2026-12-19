defmodule MetriOwlWeb.SettingsLive.Github do
  @moduledoc """
  GitHub page (port of `src/app/github/page.tsx`, `src/app/api/github-app/test/route.ts` and
  `src/app/api/github-app/remove/route.ts`): connection state, repository test (`test_repo`) and removal (`remove`).
  Registration and the manifest callback are plain HTTP (`MetriOwlWeb.GithubAppController`).
  """
  use MetriOwlWeb, :live_view

  alias MetriOwl.Settings.{GithubApp, GithubWebhookSetup}
  alias MetriOwlWeb.Feedback

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: "GitHub")
     |> MetriOwlWeb.StepUpGuard.assign_state()
     |> load()
     |> load_repos()
     |> load_hook_status()}
  end

  # Setup checklist of webhook and user authorization (asks GitHub, so in the background).
  defp load_hook_status(%{assigns: %{config: nil}} = socket), do: assign(socket, hook_status: nil)

  defp load_hook_status(socket) do
    tenant_id = socket.assigns.current_actor.tenant_id
    assign_async(socket, :hook_status, fn -> {:ok, %{hook_status: GithubWebhookSetup.status(tenant_id)}} end)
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
      summary: MetriOwl.Onboarding.summary(actor.tenant_id, actor.user_id)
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
    MetriOwlWeb.StepUpGuard.run(socket, params, fn socket -> {:noreply, socket} end)
  end

  def handle_event("repos_reload", _params, socket), do: {:noreply, load_repos(socket)}

  def handle_event("hook_reload", _params, socket), do: {:noreply, load_hook_status(socket)}

  def handle_event("configure_webhook", _params, socket) do
    case GithubWebhookSetup.configure_webhook(socket.assigns.current_actor) do
      {:ok, _url} ->
        {:noreply,
         socket
         |> Feedback.put_success(
           {"Webhook bei GitHub eingerichtet. Prüfe die übrigen Schritte der Liste.",
            "Webhook set up at GitHub. Check the remaining steps of the list."}
         )
         |> load()
         |> load_hook_status()}

      {:error, error} ->
        {:noreply, Feedback.put_error(socket, error)}
    end
  end

  def handle_event("save_client_secret", params, socket) do
    case GithubWebhookSetup.save_client_secret(socket.assigns.current_actor, params["client_secret"]) do
      :ok ->
        {:noreply,
         socket
         |> Feedback.put_success({"Client-Secret gespeichert.", "Client secret saved."})
         |> load()
         |> load_hook_status()}

      {:error, error} ->
        {:noreply, Feedback.put_error(socket, error)}
    end
  end

  def handle_event("remove", _params, socket) do
    actor = socket.assigns.current_actor
    :ok = GithubApp.remove_config(actor.tenant_id, actor)

    {:noreply,
     socket
     |> Feedback.put_success(
       {"GitHub-App-Zugangsdaten wurden aus MetriOwl entfernt.", "GitHub App credentials were removed from MetriOwl."}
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
          "Connect MetriOwl through a GitHub App to create issues from reviews – no personal tokens required."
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
        <p>{dgettext("settings", "Test a repository below to confirm that MetriOwl can access it.")}</p>
      </div>

      <.adm_section
        :if={!@config}
        id="github-setup"
        title={dgettext("settings", "Set up GitHub App")}
        description={
          dgettext(
            "settings",
            "MetriOwl creates a dedicated GitHub App for this workspace using GitHub's App Manifest. The private key is transferred automatically and stored encrypted."
          )
        }
      >
        <MetriOwlWeb.SetupGuide.github id="github-guide" />
        <.fact_list items={[
          {dgettext("settings", "Required permission"), "Issues: Read & Write"},
          {dgettext("settings", "Repository access"), dgettext("settings", "You choose during installation")}
        ]} />
        <form :if={!@step_up_active} id="github-step-up" phx-submit="confirm_step_up">
          <MetriOwlWeb.SecurityComponents.step_up_fields actor={@current_actor} locale={@locale} active={false} />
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
                "The private key is never shown in the browser; MetriOwl uses short-lived installation tokens."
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
            <MetriOwlWeb.SettingsComponents.repo_picker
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
          id="github-hooks"
          title={dgettext("settings", "Webhook and accounts")}
          description={
            dgettext(
              "settings",
              "For GitHub issues in the support inbox: GitHub reports new issues and comments at once, and every member answers under their own GitHub name."
            )
          }
        >
          <:action>
            <button type="button" class="button secondary" phx-click="hook_reload">
              {dgettext("settings", "Check again")}
            </button>
          </:action>
          <.async_result :let={status} assign={@hook_status}>
            <:loading>
              <p class="muted">{dgettext("settings", "Asking GitHub …")}</p>
            </:loading>
            <:failed>
              <p class="muted">{dgettext("settings", "GitHub could not be asked right now.")}</p>
            </:failed>
            <ol class="ghChecklist" id="github-checklist">
              <li class={check_class(status.hook == :ok and status.webhook_secret)} id="check-webhook">
                <strong>{dgettext("settings", "Webhook of this workspace")}</strong>
                <span class="admMono">{status.webhook_url}</span>
                <span :if={status.hook == :wrong_url} class="muted">
                  {dgettext("settings", "GitHub sends the events to another address.")}
                </span>
                <button
                  :if={status.hook != :ok or not status.webhook_secret}
                  type="button"
                  class="button sm"
                  phx-click="configure_webhook"
                >
                  {dgettext("settings", "Set up webhook")}
                </button>
              </li>
              <li class={check_class(status.events == :ok)} id="check-events">
                <strong>{dgettext("settings", "Events “Issues” and “Issue comment”")}</strong>
                <span :if={status.events != :ok} class="muted">
                  {dgettext(
                    "settings",
                    "On GitHub under Permissions & events, tick both events and save. GitHub does not allow MetriOwl to do this."
                  )}
                </span>
              </li>
              <li class={check_class(not is_nil(status.last_event_at))} id="check-active">
                <strong>{dgettext("settings", "Webhook active")}</strong>
                <span :if={status.last_event_at} class="muted">
                  {dgettext("settings", "Last event: %{when}",
                    when: MetriOwlWeb.Format.relative(status.last_event_at, @locale)
                  )}
                </span>
                <span :if={is_nil(status.last_event_at)} class="muted">
                  {dgettext(
                    "settings",
                    "On GitHub under General, tick “Active” for the webhook. The step counts as done with the first event."
                  )}
                </span>
              </li>
              <li class={check_class(status.client_secret)} id="check-client-secret">
                <strong>{dgettext("settings", "Client secret")}</strong>
                <span :if={!status.client_secret} class="muted">
                  {dgettext(
                    "settings",
                    "On GitHub under General, generate a client secret and enter it here. Members need it to connect their GitHub account."
                  )}
                </span>
                <form :if={!status.client_secret} id="github-client-secret" phx-submit="save_client_secret" class="ghInline">
                  <input
                    type="password"
                    name="client_secret"
                    autocomplete="off"
                    aria-label={dgettext("settings", "Client secret")}
                    required
                  />
                  <button class="button sm" type="submit">{dgettext("settings", "Save")}</button>
                </form>
              </li>
              <li class="ghCheck" id="check-callback">
                <strong>{dgettext("settings", "Callback URL")}</strong>
                <span class="admMono">{status.callback_url}</span>
                <span class="muted">
                  {dgettext(
                    "settings",
                    "On GitHub under General, enter this address as callback URL and keep “Expire user authorization tokens” on."
                  )}
                </span>
              </li>
            </ol>
          </.async_result>
          <:footer>
            <a
              class="button secondary"
              href={"https://github.com/settings/apps/#{URI.encode_www_form(@config.slug)}"}
              target="_blank"
              rel="noopener noreferrer"
            >
              {dgettext("settings", "Open app settings on GitHub")} <span aria-hidden="true">↗</span>
            </a>
          </:footer>
        </.adm_section>

        <.adm_section
          id="github-usage"
          title={dgettext("settings", "Use in MetriOwl")}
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
          <MetriOwlWeb.SetupGuide.github id="github-guide" />
        </.adm_section>

        <.adm_section id="github-danger" tone="danger" title={dgettext("settings", "Danger zone")}>
          <div class="admDangerRow">
            <div>
              <strong>{dgettext("settings", "Remove connection from MetriOwl")}</strong>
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
                  "Really remove the GitHub App credentials from MetriOwl? Issue creation will stop working."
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

  defp check_class(true), do: "ghCheck ghDone"
  defp check_class(_), do: "ghCheck"
end
