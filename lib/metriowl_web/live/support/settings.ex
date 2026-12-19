defmodule MetriOwlWeb.SupportLive.Settings do
  @moduledoc """
  `/settings/in-app-support` (tenant admins) – support settings per app: expected response time and away text in
  German and English (shown in the chat of the SDK), the switches for shake-to-report, screenshot reporting and the
  crash prompt, the retention period of the workspace and the storage used by the attachments of the app. The app is
  chosen with `?app=`. Changes go through `MetriOwl.Support.Settings`, which checks the role and the app access again
  and writes `support.settings_changed`.

  **Push to app users:** per app the APNs credential (key id, team id, bundle id, environment, the `.p8` key) and the
  FCM credential (service account JSON), with a test button and a removal. Secrets are write-only: after saving, the
  page shows that a key is configured, never the key (`MetriOwl.Support.PushCredentials`). A warning appears when the
  provider refused the credential.

  **GitHub issues** (change `add-github-issues-inbox`): the GitHub repositories of the app with the switch "Issues in
  the inbox", the state of the takeover and the last error (`MetriOwl.Support.GitHubIssues.repos/2`, `set_repo/4`).
  Without a GitHub App the switches are locked with a link to `/github`.
  """
  use MetriOwlWeb, :live_view

  import MetriOwlWeb.SupportComponents, only: [bytes: 1]

  alias MetriOwl.Support.{GitHubIssues, Inbox, PushCredentials, Settings}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket, page_title: dgettext("support", "In-app support"), apps: Inbox.apps(socket.assigns.current_actor))}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    apps = socket.assigns.apps
    app = Enum.find(apps, &(&1.id == params["app"])) || List.first(apps)
    {:noreply, socket |> assign(app: app) |> load()}
  end

  defp load(%{assigns: %{app: nil}} = socket), do: assign(socket, settings: nil)

  defp load(socket) do
    actor = socket.assigns.current_actor
    {:ok, settings} = Settings.get(actor, socket.assigns.app.id)

    assign(socket,
      settings: settings,
      retention_days: Settings.retention_days(actor.tenant_id),
      push: PushCredentials.list(actor, socket.assigns.app.id),
      storage: Settings.storage_bytes(actor, socket.assigns.app.id),
      github_app?: not is_nil(MetriOwl.Settings.GithubApp.get_config(actor.tenant_id)),
      github_repos: GitHubIssues.repos(actor, socket.assigns.app.id)
    )
  end

  @impl true
  def handle_event("choose_app", %{"app" => id}, socket),
    do: {:noreply, push_patch(socket, to: "/settings/in-app-support?app=#{URI.encode_www_form(id)}")}

  def handle_event("save", params, socket) do
    case Settings.update(socket.assigns.current_actor, socket.assigns.app.id, params) do
      :ok ->
        {:noreply, socket |> put_flash(:info, dgettext("support", "Settings saved.")) |> load()}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, MetriOwlWeb.I18n.error_message(error, socket.assigns.locale))}
    end
  end

  def handle_event("save_push", %{"provider" => provider} = params, socket) do
    case PushCredentials.save(socket.assigns.current_actor, socket.assigns.app.id, provider, params) do
      :ok ->
        {:noreply, socket |> put_flash(:info, dgettext("support", "Push credentials saved.")) |> load()}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, MetriOwlWeb.I18n.error_message(error, socket.assigns.locale))}
    end
  end

  def handle_event("test_push", %{"provider" => provider}, socket) do
    case PushCredentials.test(socket.assigns.current_actor, socket.assigns.app.id, provider) do
      :ok ->
        {:noreply, socket |> put_flash(:info, dgettext("support", "The provider accepted the credentials.")) |> load()}

      {:error, error} ->
        {:noreply, socket |> put_flash(:error, MetriOwlWeb.I18n.error_message(error, socket.assigns.locale)) |> load()}
    end
  end

  def handle_event("remove_push", %{"provider" => provider}, socket) do
    case PushCredentials.remove(socket.assigns.current_actor, socket.assigns.app.id, provider) do
      :ok ->
        {:noreply, socket |> put_flash(:info, dgettext("support", "Push credentials removed.")) |> load()}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, MetriOwlWeb.I18n.error_message(error, socket.assigns.locale))}
    end
  end

  def handle_event("toggle_github", %{"repo" => repo, "enabled" => enabled}, socket) do
    on? = enabled == "true"

    case GitHubIssues.set_repo(socket.assigns.current_actor, socket.assigns.app.id, repo, on?) do
      {:ok, _} ->
        message =
          if on?,
            do: dgettext("support", "Switched on. The open issues are taken over in the background."),
            else: dgettext("support", "Switched off. Its conversations stay readable.")

        {:noreply, socket |> put_flash(:info, message) |> load()}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, MetriOwlWeb.I18n.error_message(error, socket.assigns.locale))}
    end
  end

  defp github_state(%{enabled: false}), do: {"neutral", dgettext("support", "Off")}
  defp github_state(%{last_error: %MetriOwl.UserError{}}), do: {"bad", dgettext("support", "Error")}
  defp github_state(%{backfill_complete: false}), do: {"info", dgettext("support", "Taking over open issues …")}
  defp github_state(_), do: {"good", dgettext("support", "On")}

  defp push_state(nil), do: {"neutral", dgettext("support", "Not set up")}

  defp push_state(%{last_error: error}) when is_binary(error),
    do: {"bad", dgettext("support", "Rejected by the provider")}

  defp push_state(%{verified_at: %DateTime{}}), do: {"good", dgettext("support", "Working")}
  defp push_state(_), do: {"info", dgettext("support", "Saved, not tested yet")}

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
      title={dgettext("support", "In-app support")}
      description={
        dgettext(
          "support",
          "What the chat in your app tells users: how fast you usually answer, an away message, and which ways to report a problem are switched on."
        )
      }
    >
      <.empty_state
        :if={@app == nil}
        icon="apps"
        title={dgettext("support", "No apps yet")}
        text={dgettext("support", "Add an app first; its support settings appear here.")}
      />

      <form :if={@app} id="support-app-choice" phx-change="choose_app" class="spFilters">
        <label class="admField">
          <span class="admLabel">{dgettext("support", "App")}</span>
          <select name="app">
            <option :for={app <- @apps} value={app.id} selected={app.id == @app.id}>{app.name}</option>
          </select>
        </label>
      </form>

      <form :if={@app && @settings} id="support-settings-form" phx-submit="save" class="stack loose">
        <.adm_section
          title={dgettext("support", "Chat")}
          description={dgettext("support", "Shown to the users of %{app} when they open the chat.", app: @app.name)}
        >
          <div class="stack">
            <.field label={dgettext("support", "Expected response time")}>
              <select name="expected_response">
                <option value="" selected={@settings.expected_response == ""}>
                  {Settings.expected_response_label("")}
                </option>
                <option
                  :for={code <- Settings.expected_responses()}
                  value={code}
                  selected={@settings.expected_response == code}
                >
                  {Settings.expected_response_label(code)}
                </option>
              </select>
            </.field>
            <.field
              label={dgettext("support", "Away message (German)")}
              optional={dgettext("support", "optional")}
              hint={dgettext("support", "Shown while nobody is available. Leave empty to show nothing.")}
            >
              <textarea name="away_text_de" rows="3" maxlength="500">{@settings.away_text["de"]}</textarea>
            </.field>
            <.field
              label={dgettext("support", "Away message (English)")}
              optional={dgettext("support", "optional")}
              hint={dgettext("support", "Also used for every language without its own message.")}
            >
              <textarea name="away_text_en" rows="3" maxlength="500">{@settings.away_text["en"]}</textarea>
            </.field>
          </div>
        </.adm_section>

        <.adm_section
          title={dgettext("support", "Ways to report a problem")}
          description={dgettext("support", "The SDK reads these switches with every check; apps need no update.")}
        >
          <div class="stack">
            <input type="hidden" name="shake_enabled" value="false" />
            <.check_field
              name="shake_enabled"
              value="true"
              checked={@settings.shake_enabled}
              label={dgettext("support", "Shake to report")}
              description={dgettext("support", "Shaking the device opens the report form.")}
            />
            <input type="hidden" name="screenshot_enabled" value="false" />
            <.check_field
              name="screenshot_enabled"
              value="true"
              checked={@settings.screenshot_enabled}
              label={dgettext("support", "Offer to report after a screenshot")}
              description={
                dgettext("support", "After the user takes a screenshot, the app offers to send it with a message.")
              }
            />
            <input type="hidden" name="crash_prompt_enabled" value="false" />
            <.check_field
              name="crash_prompt_enabled"
              value="true"
              checked={@settings.crash_prompt_enabled}
              label={dgettext("support", "Ask after a crash")}
              description={
                dgettext(
                  "support",
                  "At the next start after a crash the app asks whether the user wants to tell you what happened."
                )
              }
            />
          </div>
        </.adm_section>

        <.adm_section
          title={dgettext("support", "Data")}
          description={
            dgettext(
              "support",
              "Conversations are deleted automatically after this time without a new message. The setting applies to the whole workspace."
            )
          }
        >
          <div class="stack">
            <.field
              label={dgettext("support", "Keep conversations for (days)")}
              hint={dgettext("support", "Between 7 and 3650 days.")}
            >
              <input type="number" name="retention_days" min="7" max="3650" value={@retention_days} />
            </.field>
            <.fact_list items={[{dgettext("support", "Storage used by images of this app"), bytes(@storage)}]} />
          </div>
        </.adm_section>

        <div>
          <button type="submit" class="button primary">{dgettext("support", "Save settings")}</button>
        </div>
      </form>

      <div :if={@app && @settings} class="stack loose spPush" id="support-push">
        <.adm_section
          title={dgettext("support", "Push notifications to app users (optional)")}
          description={
            dgettext(
              "support",
              "Support and announcements work without push. With credentials, users get a push when the team replies, and announcements can be sent as push to users who allowed it. Keys are stored encrypted and never shown again."
            )
          }
        >
          <% {tone, label} = push_state(@push["apns"]) %>
          <form id="push-apns-form" phx-submit="save_push" class="stack">
            <input type="hidden" name="provider" value="apns" />
            <h3 class="spSideTitle">
              Apple (APNs)
              <.status_pill tone={tone}>{label}</.status_pill>
            </h3>
            <p :if={@push["apns"] && @push["apns"].last_error} class="fieldError admError" role="alert">
              {dgettext(
                "support",
                "Apple rejected the credentials. Pushes are not sent until you save a working key. Replies stay available in the app."
              )}
            </p>
            <div class="spFormGrid">
              <.field label={dgettext("support", "Key ID")}>
                <input
                  type="text"
                  name="key_id"
                  value={@push["apns"] && @push["apns"].config["key_id"]}
                  maxlength="10"
                  required
                />
              </.field>
              <.field label={dgettext("support", "Team ID")}>
                <input
                  type="text"
                  name="team_id"
                  value={@push["apns"] && @push["apns"].config["team_id"]}
                  maxlength="10"
                  required
                />
              </.field>
              <.field label={dgettext("support", "Bundle ID")}>
                <input type="text" name="bundle_id" value={@push["apns"] && @push["apns"].config["bundle_id"]} required />
              </.field>
              <.field
                label={dgettext("support", "Environment")}
                hint={dgettext("support", "Used when the app does not send one with its token.")}
              >
                <select name="environment">
                  <option value="production" selected={!@push["apns"] || @push["apns"].config["environment"] != "sandbox"}>
                    {dgettext("support", "Production")}
                  </option>
                  <option value="sandbox" selected={@push["apns"] && @push["apns"].config["environment"] == "sandbox"}>
                    {dgettext("support", "Sandbox")}
                  </option>
                </select>
              </.field>
            </div>
            <.secret_field
              label={dgettext("support", "Authentication key (.p8)")}
              name="private_key"
              multiline
              configured={@push["apns"] != nil}
              required={@push["apns"] == nil}
              placeholder="-----BEGIN PRIVATE KEY-----"
              locale={@locale}
            />
            <div class="spSend">
              <button type="submit" class="button primary">{dgettext("support", "Save Apple credentials")}</button>
              <button
                :if={@push["apns"]}
                type="button"
                class="button secondary"
                phx-click="test_push"
                phx-value-provider="apns"
              >
                {dgettext("support", "Test")}
              </button>
              <button
                :if={@push["apns"]}
                type="button"
                class="button ghost"
                phx-click="remove_push"
                phx-value-provider="apns"
                data-confirm={dgettext("support", "Remove the Apple push credentials of this app?")}
              >
                {dgettext("support", "Remove")}
              </button>
            </div>
          </form>

          <% {fcm_tone, fcm_label} = push_state(@push["fcm"]) %>
          <form id="push-fcm-form" phx-submit="save_push" class="stack">
            <input type="hidden" name="provider" value="fcm" />
            <h3 class="spSideTitle">
              Google (FCM)
              <.status_pill tone={fcm_tone}>{fcm_label}</.status_pill>
            </h3>
            <p :if={@push["fcm"] && @push["fcm"].last_error} class="fieldError admError" role="alert">
              {dgettext(
                "support",
                "Google rejected the service account. Pushes are not sent until you save a working one. Replies stay available in the app."
              )}
            </p>
            <.fact_list
              :if={@push["fcm"]}
              items={[
                {dgettext("support", "Project"), @push["fcm"].config["project_id"]},
                {dgettext("support", "Service account"), @push["fcm"].config["client_email"]}
              ]}
            />
            <.secret_field
              label={dgettext("support", "Service account (JSON)")}
              name="service_account"
              multiline
              configured={@push["fcm"] != nil}
              required={@push["fcm"] == nil}
              placeholder={~s({ "type": "service_account", … })}
              locale={@locale}
            />
            <div class="spSend">
              <button type="submit" class="button primary">{dgettext("support", "Save Google credentials")}</button>
              <button
                :if={@push["fcm"]}
                type="button"
                class="button secondary"
                phx-click="test_push"
                phx-value-provider="fcm"
              >
                {dgettext("support", "Test")}
              </button>
              <button
                :if={@push["fcm"]}
                type="button"
                class="button ghost"
                phx-click="remove_push"
                phx-value-provider="fcm"
                data-confirm={dgettext("support", "Remove the Google push credentials of this app?")}
              >
                {dgettext("support", "Remove")}
              </button>
            </div>
          </form>
        </.adm_section>
      </div>

      <div :if={@app && @settings} class="stack loose" id="support-github">
        <.adm_section
          title={dgettext("support", "GitHub issues")}
          description={
            dgettext(
              "support",
              "Issues of a switched-on repository appear in the support inbox as conversations. Replies are posted on GitHub under the name of the team member; closing and reopening follow in both directions."
            )
          }
        >
          <p :if={!@github_app?} class="notice warn" id="github-needs-app">
            {dgettext("support", "This needs the GitHub App of the workspace.")}
            <.link navigate="/github">{dgettext("support", "Set up GitHub")}</.link>
          </p>
          <p :if={@github_app? and @github_repos == []} class="muted">
            {dgettext("support", "This app has no GitHub repository yet. Add one under Apps.")}
          </p>
          <ul :if={@github_repos != []} class="spGithubRepos">
            <li :for={entry <- @github_repos} id={"github-repo-#{String.replace(entry.repo, ~r/[^A-Za-z0-9_-]/, "-")}"}>
              <% {tone, label} = github_state(entry) %>
              <div>
                <strong class="spIssueRef">{entry.repo}</strong>
                <.status_pill tone={tone}>{label}</.status_pill>
                <p :if={entry.synced_at} class="muted">
                  {dgettext("support", "Last sync: %{when}", when: MetriOwlWeb.Format.relative(entry.synced_at, @locale))}
                </p>
                <p :if={entry.last_error} class="fieldError admError">
                  {MetriOwlWeb.I18n.error_message(entry.last_error, @locale)}
                </p>
                <p :if={entry.taken_by && !entry.enabled} class="muted">
                  {dgettext("support", "Switched on for the app %{app}.", app: entry.taken_by)}
                </p>
              </div>
              <button
                type="button"
                class={if entry.enabled, do: "button secondary sm", else: "button sm"}
                phx-click="toggle_github"
                phx-value-repo={entry.repo}
                phx-value-enabled={if entry.enabled, do: "false", else: "true"}
                disabled={!entry.enabled and (!@github_app? or entry.taken_by != nil)}
              >
                {if entry.enabled,
                  do: dgettext("support", "Switch off"),
                  else: dgettext("support", "Issues in the inbox")}
              </button>
            </li>
          </ul>
        </.adm_section>
      </div>
    </Layouts.settings>
    """
  end
end
