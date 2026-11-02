defmodule ReviewRelayWeb.AppsLive.Index do
  @moduledoc "Admin app settings `/apps` (`src/app/apps/page.tsx`) incl. adding Android-only apps."
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.ReviewComponents
  import ReviewRelayWeb.ReviewsLive.Helpers

  alias Phoenix.LiveView.JS
  alias ReviewRelay.Reviews.AppSettings
  alias ReviewRelayWeb.Format

  @impl true
  def mount(_params, _session, socket), do: {:ok, socket |> assign(page_title: "Apps") |> load() |> load_github_repos()}

  # Repositories of the connected GitHub App for the repository picker of the GitHub escalation (in the background).
  defp load_github_repos(%{assigns: %{github_app: nil}} = socket), do: assign(socket, github_repos: nil)

  defp load_github_repos(socket) do
    tenant_id = actor(socket).tenant_id

    assign_async(
      socket,
      :github_repos,
      fn ->
        with {:ok, repos} <- ReviewRelay.Settings.GithubApp.list_repositories(tenant_id),
             do: {:ok, %{github_repos: repos}}
      end,
      reset: true
    )
  end

  defp load(socket) do
    actor = actor(socket)

    github_app =
      try do
        Ash.read_one!(ReviewRelay.Settings.GithubAppConfig, ReviewRelay.Tenancy.system_opts(actor.tenant_id))
      rescue
        _ -> nil
      end

    assign(socket,
      apps: AppSettings.apps(actor),
      targets: AppSettings.telegram_targets(actor.tenant_id),
      google_connections: AppSettings.google_connections(actor),
      github_app: github_app,
      models: ReviewRelay.AI.Models.suggestions()
    )
  end

  @impl true
  def handle_event("save_app", params, socket) do
    {:noreply, socket |> result(AppSettings.update_app(actor(socket), params)) |> load()}
  end

  def handle_event("github_repos_reload", _params, socket), do: {:noreply, load_github_repos(socket)}

  def handle_event("create_android", params, socket) do
    {:noreply, socket |> result(AppSettings.create_android(actor(socket), params)) |> load()}
  end

  defp status(app, locale) do
    android_only = is_nil(app.connection_id)
    last_error = if android_only, do: app.google_last_error, else: app.last_error
    last_polled = if android_only, do: app.google_last_polled_at, else: app.last_polled_at
    t = fn de, en -> ReviewRelayWeb.I18n.tr(locale, de, en) end

    cond do
      last_error -> {"bad", t.("Synchronisierung fehlgeschlagen", "Sync failed")}
      not app.enabled or (android_only and not app.google_play_enabled) -> {"neutral", t.("Pausiert", "Paused")}
      last_polled -> {"good", t.("Aktiv", "Active")}
      true -> {"warn", t.("Noch nicht synchronisiert", "Not synced yet")}
    end
  end

  defp stores(app) do
    [app.connection_id && "App Store", app.google_play_enabled && app.google_package_name && "Google Play"]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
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
      title="Apps"
      description={
        tx(
          "Review-Verarbeitung, KI-Kontext, Freigaben und Eskalationen pro App. App-Store-Apps werden über App Store Connect synchronisiert, reine Android-Apps legst du unten an.",
          "Review handling, AI context, approvals and escalations per app. App Store apps are synced from App Store Connect; add Android-only apps below."
        )
      }
    >
      <datalist id="openai-model-suggestions"><option :for={model <- @models} value={model.id}>{model.label}</option></datalist>

      <.adm_section
        flush
        title={tx("Deine Apps", "Your apps")}
        description={tx("Zum Konfigurieren eine App aufklappen.", "Expand an app to configure it.")}
      >
        <:status>
          <.status_pill tone="info">
            {if length(@apps) == 1,
              do: tx("1 App", "1 app"),
              else: tx("%{count} Apps", "%{count} apps", count: length(@apps))}
          </.status_pill>
        </:status>
        <%= if @apps != [] do %>
          <div class="admList">
            <%!-- Open/closed belongs to the browser: saving an app must not fold the list (and jump the page). --%>
            <details
              :for={app <- @apps}
              class="admDisclosure"
              open={length(@apps) == 1}
              id={"app-#{app.id}"}
              phx-mounted={JS.ignore_attributes("open")}
            >
              <summary>
                <span class="admRowMain">
                  <span class="admRowTitle">{app.name}</span>
                  <span class="admRowMeta">
                    <span class="admMono">{app.bundle_id || app.apple_id || app.google_package_name}</span>{if stores(app) !=
                                                                                                                 "",
                                                                                                               do:
                                                                                                                 " · #{stores(app)}"}{if if(
                                                                                                                                           is_nil(
                                                                                                                                             app.connection_id
                                                                                                                                           ),
                                                                                                                                           do:
                                                                                                                                             app.google_last_polled_at,
                                                                                                                                           else:
                                                                                                                                             app.last_polled_at
                                                                                                                                         ),
                                                                                                                                         do:
                                                                                                                                           " · #{tx("Zuletzt abgefragt", "Last polled")} #{Format.date_time(if(is_nil(app.connection_id), do: app.google_last_polled_at, else: app.last_polled_at), @locale)}"}
                  </span>
                </span>
                <span class="admSummaryEnd">
                  <.status_pill tone={elem(status(app, @locale), 0)}>{elem(status(app, @locale), 1)}</.status_pill>
                  <span class="admChevron" aria-hidden="true"></span>
                </span>
              </summary>
              <form class="admDisclosureBody" phx-submit="save_app" id={"app-form-#{app.id}"}>
                <input type="hidden" name="appId" value={app.id} />
                <details
                  :if={if is_nil(app.connection_id), do: app.google_last_error, else: app.last_error}
                  id={"app-#{app.id}-error"}
                  class="admTech"
                  phx-mounted={JS.ignore_attributes("open")}
                >
                  <summary>{tx("Technische Fehlerdetails", "Technical error details")}</summary>
                  <pre>{if is_nil(app.connection_id), do: app.google_last_error, else: app.last_error}</pre>
                </details>
                <p :if={is_nil(app.connection_id)} class="admHint">
                  {tx(
                    "Nur Google Play. Verbindung und Package-Name verwaltest du unter ",
                    "Google Play only. Manage its connection and package name under "
                  )}<.link navigate="/settings/google-play" style="color: var(--accent); font-weight: 650">{tx("Einstellungen › Google Play", "Settings › Google Play")}</.link>.
                </p>

                <h3 class="admSubhead">{tx("Allgemein", "General")}</h3>
                <.check_field
                  name="enabled"
                  label={tx("Reviews dieser App abfragen", "Poll reviews for this app")}
                  description={
                    tx(
                      "Wenn deaktiviert, holt ReviewRelay keine neuen Reviews für diese App.",
                      "When disabled, ReviewRelay does not fetch new reviews for this app."
                    )
                  }
                  checked={app.enabled}
                />
                <div class="admGrid2">
                  <.field
                    label={tx("Telegram-Ziel", "Telegram target")}
                    hint={
                      if @targets == [],
                        do: tx("Noch keine Telegram-Ziele eingerichtet.", "No Telegram targets configured yet.")
                    }
                  >
                    <select name="telegramTargetId">
                      <option value="">{tx("Standardziel verwenden", "Use default target")}</option>
                      <option :for={target <- @targets} value={target.id} selected={target.id == app.telegram_target_id}>
                        {target.name}{if Map.get(target, :is_default), do: " (#{tx("Standard", "default")})"}
                      </option>
                    </select>
                  </.field>
                  <.field
                    label={tx("OpenAI-Modell", "OpenAI model")}
                    optional={tx("optional", "optional")}
                    hint={tx("Leer = globales Standardmodell.", "Blank = global default model.")}
                  >
                    <input
                      name="modelOverride"
                      list="openai-model-suggestions"
                      value={app.model_override}
                      placeholder={tx("Globales Standardmodell", "Global default model")}
                      autocomplete="off"
                      spellcheck="false"
                    />
                  </.field>
                </div>

                <h3 class="admSubhead">{tx("KI-Wissensbasis", "AI knowledge")}</h3>
                <p class="admHint" style="margin-top: -8px">
                  {tx(
                    "Diese Angaben fließen in jeden KI-Antwortentwurf für diese App ein.",
                    "These details are included in every AI response draft for this app."
                  )}
                </p>
                <div class="admGrid2">
                  <.field
                    label={tx("Support-E-Mail", "Support email")}
                    error={tx("Bitte eine gültige E-Mail-Adresse eingeben.", "Please enter a valid email address.")}
                  >
                    <input
                      type="email"
                      name="supportEmail"
                      value={app.support_email}
                      placeholder="support@example.com"
                      autocomplete="off"
                    />
                  </.field>
                  <.field
                    label={tx("Support-URL", "Support URL")}
                    error={
                      tx(
                        "Bitte eine vollständige URL mit https:// eingeben.",
                        "Please enter a full URL including https://."
                      )
                    }
                  >
                    <input
                      type="url"
                      name="supportUrl"
                      value={app.support_url}
                      placeholder="https://example.com/support"
                      autocomplete="off"
                    />
                  </.field>
                  <.field label={tx("Tonalität", "Tone")}>
                    <input
                      name="tone"
                      value={app.tone}
                      placeholder={tx("freundlich, knapp, sachlich", "friendly, concise, factual")}
                    />
                  </.field>
                  <.field label={tx("Ansprache", "Form of address")}>
                    <input
                      name="addressing"
                      value={app.addressing}
                      placeholder={tx("Du / Sie / neutral", "informal / formal / neutral")}
                    />
                  </.field>
                </div>
                <.field label={tx("Bekannte Probleme / aktuelle Fakten", "Known issues / current facts")}>
                  <textarea name="knownIssues">{app.known_issues}</textarea>
                </.field>
                <div class="admGrid2">
                  <.field label={tx("Erlaubte Aussagen", "Allowed claims")}>
                    <textarea name="allowedClaims">{app.allowed_claims}</textarea>
                  </.field>
                  <.field label={tx("Verbotene Aussagen", "Forbidden claims")}>
                    <textarea name="forbiddenClaims">{app.forbidden_claims}</textarea>
                  </.field>
                </div>
                <div class="admGrid2">
                  <.field
                    label={tx("Maximale Antwortlänge (Zeichen)", "Maximum response length (characters)")}
                    optional={tx("optional", "optional")}
                    error={tx("Zwischen 100 und 4000.", "Between 100 and 4000.")}
                  >
                    <input
                      type="number"
                      inputmode="numeric"
                      name="responseMaxChars"
                      min="100"
                      max="4000"
                      value={app.response_max_chars}
                    />
                  </.field>
                </div>
                <.field label={tx("Zusätzlicher App-Kontext", "Additional app context")}>
                  <textarea name="aiPrompt">{app.ai_prompt}</textarea>
                </.field>

                <h3 class="admSubhead">{tx("Workflow", "Workflow")}</h3>
                <div class="admCheckGroup">
                  <.check_field
                    name="autoClassifyReviews"
                    label={tx("Neue Reviews automatisch klassifizieren", "Automatically classify new reviews")}
                    description={tx("Die KI vergibt passende Labels.", "The AI assigns matching labels.")}
                    checked={app.auto_classify_reviews}
                  />
                  <.check_field
                    name="requiresAdminApproval"
                    label={tx("Admin-Freigabe vor Veröffentlichung", "Require admin approval before publishing")}
                    description={
                      tx(
                        "Antworten von Bearbeitern landen erst unter Freigaben.",
                        "Responses from editors go to Approvals first."
                      )
                    }
                    checked={app.requires_admin_approval}
                  />
                  <.check_field
                    name="slaEnabled"
                    label={tx("SLA für neue Reviews", "SLA for new reviews")}
                    description={
                      tx(
                        "Markiert Reviews, die nicht rechtzeitig beantwortet wurden.",
                        "Flags reviews that were not answered in time."
                      )
                    }
                    checked={app.sla_enabled}
                  />
                </div>
                <div class="admGrid2">
                  <.field
                    label={tx("SLA 1–2 Sterne (Stunden)", "SLA 1–2 stars (hours)")}
                    error={tx("Zwischen 1 und 720.", "Between 1 and 720.")}
                  >
                    <input type="number" inputmode="numeric" name="slaLowHours" min="1" max="720" value={app.sla_low_hours} />
                  </.field>
                  <.field
                    label={tx("SLA 3–5 Sterne (Stunden)", "SLA 3–5 stars (hours)")}
                    error={tx("Zwischen 1 und 720.", "Between 1 and 720.")}
                  >
                    <input
                      type="number"
                      inputmode="numeric"
                      name="slaNormalHours"
                      min="1"
                      max="720"
                      value={app.sla_normal_hours}
                    />
                  </.field>
                </div>

                <h3 class="admSubhead">{tx("GitHub-Eskalation", "GitHub escalation")}</h3>
                <div class="admDangerRow">
                  <div>
                    <span class="admHint">
                      {if @github_app,
                        do:
                          tx(
                            "Issues werden über die GitHub App „%{name}“ erstellt.",
                            "Issues are created through the GitHub App “%{name}”.",
                            name: @github_app.name || @github_app.slug
                          ),
                        else:
                          tx(
                            "Noch keine GitHub App verbunden – ohne sie können keine Issues erstellt werden.",
                            "No GitHub App connected yet – issues cannot be created without it."
                          )}
                    </span>
                  </div>
                  <%= if @github_app do %>
                    <.status_pill tone="good">{tx("GitHub App verbunden", "GitHub App connected")}</.status_pill>
                  <% else %>
                    <.link class="button secondary" navigate="/github">{tx("GitHub App einrichten", "Set up GitHub App")}</.link>
                  <% end %>
                </div>
                <ReviewRelayWeb.SettingsComponents.repo_picker
                  id={"app-github-repo-#{app.id}"}
                  name="githubRepo"
                  value={app.github_repo}
                  label={tx("GitHub-Repository", "GitHub repository")}
                  optional={tx("optional", "optional")}
                  repos={@github_repos}
                  reload="github_repos_reload"
                  locale={@locale}
                />
                <details id={"app-#{app.id}-pat"} class="admTech admLegacy" phx-mounted={JS.ignore_attributes("open")}>
                  <summary>
                    {tx("Alternative: Persönlicher Zugriffstoken (PAT)", "Alternative: Personal Access Token (PAT)")}
                  </summary>
                  <div class="admForm" style="margin-top: 10px">
                    <p class="admHint">
                      {tx(
                        "Für Fälle, in denen die GitHub App nicht genutzt werden kann. Ist eine GitHub App eingerichtet, hat sie Vorrang; der Token dient dann nur als Rückfallebene.",
                        "For cases where the GitHub App cannot be used. If a GitHub App is set up it takes precedence and the token is only used as a fallback."
                      )}
                    </p>
                    <.secret_field
                      locale={@locale}
                      label={tx("GitHub Fine-grained PAT", "GitHub fine-grained PAT")}
                      name="githubToken"
                      configured={app.github_token_encrypted not in [nil, ""]}
                      placeholder="github_pat_…"
                      clear_name="clearGithubToken"
                      clear_label={tx("Gespeicherten Token entfernen", "Remove stored token")}
                    />
                  </div>
                </details>

                <div class="admRowActions">
                  <button class="button" type="submit">{tx("„%{name}“ speichern", "Save “%{name}”", name: app.name)}</button>
                </div>
              </form>
            </details>
          </div>
        <% else %>
          <.empty_state title={tx("Noch keine Apps", "No apps yet")}>
            {tx(
              "Synchronisiere deine Apps über eine App-Store-Connect-Verbindung oder lege unten eine reine Android-App an.",
              "Sync your apps through an App Store Connect connection, or add an Android-only app below."
            )}
            <.link navigate="/connections" style="color: var(--accent); font-weight: 650">{tx(
              "Zu App Store Connect",
              "Go to App Store Connect"
            )}</.link>
          </.empty_state>
        <% end %>
      </.adm_section>

      <.adm_section
        id="add-android-app"
        title={tx("Android-App hinzufügen", "Add Android app")}
        description={
          tx(
            "Für Apps, die nur bei Google Play gelistet sind. Apps mit App-Store-Eintrag ordnest du stattdessen unter Plattform › Google Play zu.",
            "For apps listed only on Google Play. For apps that are also on the App Store, map the package name under Platform › Google Play instead."
          )
        }
      >
        <%= if @google_connections != [] do %>
          <form class="admForm" phx-submit="create_android" id="create-android-form">
            <div class="admGrid2">
              <.field label={tx("App-Name", "App name")} error={tx("Bitte einen Namen eingeben.", "Please enter a name.")}>
                <input name="name" required maxlength="100" autocomplete="off" />
              </.field>
              <.field
                label={tx("Package-Name", "Package name")}
                hint={
                  tx(
                    "Wie in der Google Play Console, z. B. com.example.app.",
                    "As shown in the Google Play Console, e.g. com.example.app."
                  )
                }
                error={tx("Format: com.example.app", "Format: com.example.app")}
              >
                <input
                  name="packageName"
                  required
                  maxlength="150"
                  pattern="[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+"
                  placeholder="com.example.app"
                  autocapitalize="none"
                  autocomplete="off"
                  spellcheck="false"
                  class="admMono"
                />
              </.field>
            </div>
            <.field
              label={tx("Google-Play-Verbindung", "Google Play connection")}
              error={tx("Bitte eine Verbindung auswählen.", "Please select a connection.")}
            >
              <select name="googleConnectionId" required>
                <option value="" disabled selected={length(@google_connections) != 1}>
                  {tx("Verbindung auswählen", "Select connection")}
                </option>
                <option :for={c <- @google_connections} value={c.id} selected={length(@google_connections) == 1}>
                  {c.name}{if !c.enabled, do: " (#{tx("deaktiviert", "disabled")})"}
                </option>
              </select>
            </.field>
            <div class="admRowActions">
              <button class="button" type="submit">{txc("button", "Android-App anlegen", "Add Android app")}</button>
            </div>
          </form>
        <% else %>
          <.empty_state title={tx("Noch keine Google-Play-Verbindung", "No Google Play connection yet")}>
            {tx("Lege zuerst einen Google-Play-Service-Account an.", "Add a Google Play service account first.")}
            <.link navigate="/settings/google-play" style="color: var(--accent); font-weight: 650">{tx(
              "Zu Google Play",
              "Go to Google Play"
            )}</.link>
          </.empty_state>
        <% end %>
      </.adm_section>
    </Layouts.settings>
    """
  end
end
