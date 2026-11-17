defmodule ReviewRelayWeb.AppsLive.Index do
  @moduledoc """
  Admin app settings (`src/app/apps/page.tsx`): `/apps` lists the apps (and adds Android-only apps), `/apps/:id` is
  the settings page of one app. Its section “Stores” (`#stores`) shows which store accounts serve the app and holds
  the Google Play mapping (account, package name, review polling, test) and, for Android-only apps, the merge into
  the iOS app of the same product (`AppMerge.merge/3`).
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.ReviewComponents
  import ReviewRelayWeb.ReviewsLive.Helpers

  alias Phoenix.LiveView.JS
  alias ReviewRelay.Reviews.{AppMerge, AppSettings, Connections}
  alias ReviewRelayWeb.Format
  alias ReviewRelayWeb.StoresLive.Data

  @impl true
  def mount(_params, _session, socket), do: {:ok, socket |> assign(app_id: nil, github_repos: nil) |> load()}

  @impl true
  def handle_params(%{"id" => id}, _uri, socket) do
    socket = socket |> assign(app_id: id) |> assign_app()

    case socket.assigns.app do
      nil -> raise ReviewRelayWeb.ReviewsLive.NotFoundError
      app -> {:noreply, socket |> assign(page_title: app.name) |> load_github_repos()}
    end
  end

  def handle_params(_params, _uri, socket),
    do: {:noreply, socket |> assign(app_id: nil, page_title: "Apps") |> assign_app()}

  # The entry of this subpage was removed meanwhile (other tab, other admin): back to the list instead of showing
  # the list under the entry's address.
  defp leave_if_gone(%{assigns: %{app_id: id, app: nil}} = socket) when is_binary(id),
    do: push_navigate(socket, to: "/apps")

  defp leave_if_gone(socket), do: socket

  defp assign_app(socket),
    do: assign(socket, app: socket.assigns.app_id && Enum.find(socket.assigns.apps, &(&1.id == socket.assigns.app_id)))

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
        Ash.read_one!(ReviewRelay.Settings.GithubAppConfig, ReviewRelay.Tenancy.opts(actor))
      rescue
        _ -> nil
      end

    assign(socket,
      apps: AppSettings.apps(actor),
      targets: AppSettings.telegram_targets(actor.tenant_id),
      google_connections: AppSettings.google_connections(actor),
      apple_connections: Connections.list(actor),
      github_app: github_app,
      models: ReviewRelay.AI.Models.suggestions()
    )
  end

  @impl true
  def handle_event("save_app", params, socket) do
    {:noreply,
     socket |> result(AppSettings.update_app(actor(socket), params)) |> load() |> assign_app() |> leave_if_gone()}
  end

  def handle_event("github_repos_reload", _params, socket), do: {:noreply, load_github_repos(socket)}

  def handle_event("save_google_app", %{"intent" => "test"} = params, socket) do
    params = Map.put(params, "appId", socket.assigns.app_id)

    {:noreply,
     socket |> result(AppSettings.test_google(actor(socket), params)) |> load() |> assign_app() |> leave_if_gone()}
  end

  def handle_event("save_google_app", params, socket) do
    params = Map.put(params, "appId", socket.assigns.app_id)

    {:noreply,
     socket |> result(AppSettings.save_google_app(actor(socket), params)) |> load() |> assign_app() |> leave_if_gone()}
  end

  # The Android-only app is gone after the merge: the merged (target) app's page follows.
  def handle_event("merge_app", %{"targetId" => target_id}, %{assigns: %{app_id: source_id}} = socket)
      when is_binary(source_id) do
    case AppMerge.merge(actor(socket), source_id, target_id) do
      {:ok, _} = ok -> {:noreply, socket |> result(ok) |> push_navigate(to: "/apps/#{target_id}#stores")}
      error -> {:noreply, socket |> result(error) |> load() |> assign_app() |> leave_if_gone()}
    end
  end

  def handle_event("merge_app", _params, socket), do: {:noreply, socket}

  def handle_event("create_android", params, socket) do
    {:noreply, socket |> result(AppSettings.create_android(actor(socket), params)) |> load()}
  end

  # Overall fetch state of an app over the stores it is linked in (same states and words as its "Stores" section): an
  # app in both stores (e.g. after a merge) shows a Google Play error as well; apps of disabled accounts are paused.
  defp status(app, apple_connections, google_connections, locale) do
    states =
      [
        store_state(:apple, apple_connections, app.connection_id, app),
        store_state(:google, google_connections, app.google_play_connection_id, app)
      ]
      |> Enum.reject(&(&1 == :none))

    state =
      cond do
        states == [] -> :none
        :error in states -> :error
        :ok in states -> :ok
        :pending in states -> :pending
        true -> :off
      end

    {app_tone(state), pair(app_state_text(state), locale)}
  end

  defp stores(app) do
    [app.connection_id && "App Store", app.google_play_enabled && app.google_package_name && "Google Play"]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
  end

  defp identifier(app), do: app.bundle_id || app.apple_id || app.google_package_name
  defp last_error(app), do: if(is_nil(app.connection_id), do: app.google_last_error, else: app.last_error)
  defp last_polled(app), do: if(is_nil(app.connection_id), do: app.google_last_polled_at, else: app.last_polled_at)

  # "App Store · Google Play · Last fetched …" after the identifier.
  defp meta_rest(app, locale) do
    polled =
      last_polled(app) && "#{tx("Zuletzt abgefragt", "Last fetched")} #{Format.date_time(last_polled(app), locale)}"

    Enum.map_join(Enum.filter([stores(app), polled], &(&1 not in [nil, ""])), &" · #{&1}")
  end

  @impl true
  def render(%{app: %{}} = assigns) do
    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={@app.name}
      description={"#{identifier(@app)}#{meta_rest(@app, @locale)}"}
      back={%{href: ~p"/apps", label: "Apps"}}
    >
      <:actions>
        <.status_pill tone={elem(status(@app, @apple_connections, @google_connections, @locale), 0)}>
          {elem(status(@app, @apple_connections, @google_connections, @locale), 1)}
        </.status_pill>
      </:actions>
      <datalist id="openai-model-suggestions"><option :for={model <- @models} value={model.id}>{model.label}</option></datalist>

      <.stores_section
        app={@app}
        apps={@apps}
        apple_connections={@apple_connections}
        google_connections={@google_connections}
        locale={@locale}
      />

      <form class="admForm admStack" phx-submit="save_app" id={"app-form-#{@app.id}"}>
        <input type="hidden" name="appId" value={@app.id} />

        <.adm_section id="app-general" title={tx("Allgemein", "General")}>
          <details
            :if={last_error(@app)}
            id={"app-#{@app.id}-error"}
            class="admTech"
            phx-mounted={JS.ignore_attributes("open")}
          >
            <summary>{tx("Technische Details", "Technical details")}</summary>
            <pre>{last_error(@app)}</pre>
          </details>
          <.check_field
            name="enabled"
            label={tx("Reviews dieser App abfragen", "Fetch reviews for this app")}
            description={
              tx(
                "Wenn deaktiviert, holt ReviewRelay keine neuen Reviews für diese App.",
                "When disabled, ReviewRelay does not fetch new reviews for this app."
              )
            }
            checked={@app.enabled}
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
                <option :for={target <- @targets} value={target.id} selected={target.id == @app.telegram_target_id}>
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
                value={@app.model_override}
                placeholder={tx("Globales Standardmodell", "Global default model")}
                autocomplete="off"
                spellcheck="false"
              />
            </.field>
          </div>
        </.adm_section>

        <.adm_section
          id="app-knowledge"
          title={tx("KI-Wissensbasis", "AI knowledge")}
          description={
            tx(
              "Diese Angaben fließen in jeden KI-Antwortentwurf für diese App ein.",
              "These details are included in every AI response draft for this app."
            )
          }
        >
          <div class="admGrid2">
            <.field
              label={tx("Support-E-Mail", "Support email")}
              error={tx("Bitte eine gültige E-Mail-Adresse eingeben.", "Please enter a valid email address.")}
            >
              <input
                type="email"
                name="supportEmail"
                value={@app.support_email}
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
                value={@app.support_url}
                placeholder="https://example.com/support"
                autocomplete="off"
              />
            </.field>
            <.field label={tx("Tonalität", "Tone")}>
              <input
                name="tone"
                value={@app.tone}
                placeholder={tx("freundlich, knapp, sachlich", "friendly, concise, factual")}
              />
            </.field>
            <.field label={tx("Ansprache", "Form of address")}>
              <input
                name="addressing"
                value={@app.addressing}
                placeholder={tx("Du / Sie / neutral", "informal / formal / neutral")}
              />
            </.field>
          </div>
          <.field label={tx("Bekannte Probleme / aktuelle Fakten", "Known issues / current facts")}>
            <textarea name="knownIssues">{@app.known_issues}</textarea>
          </.field>
          <div class="admGrid2">
            <.field label={tx("Erlaubte Aussagen", "Allowed claims")}>
              <textarea name="allowedClaims">{@app.allowed_claims}</textarea>
            </.field>
            <.field label={tx("Verbotene Aussagen", "Forbidden claims")}>
              <textarea name="forbiddenClaims">{@app.forbidden_claims}</textarea>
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
                value={@app.response_max_chars}
              />
            </.field>
          </div>
          <.field label={tx("Zusätzlicher App-Kontext", "Additional app context")}>
            <textarea name="aiPrompt">{@app.ai_prompt}</textarea>
          </.field>
        </.adm_section>

        <.adm_section id="app-workflow" title={tx("Workflow", "Workflow")}>
          <div class="admCheckGroup">
            <.check_field
              name="autoClassifyReviews"
              label={tx("Neue Reviews automatisch klassifizieren", "Automatically classify new reviews")}
              description={tx("Die KI vergibt passende Labels.", "The AI assigns matching labels.")}
              checked={@app.auto_classify_reviews}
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
              checked={@app.requires_admin_approval}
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
              checked={@app.sla_enabled}
            />
          </div>
          <div class="admGrid2">
            <.field
              label={tx("SLA 1–2 Sterne (Stunden)", "SLA 1–2 stars (hours)")}
              error={tx("Zwischen 1 und 720.", "Between 1 and 720.")}
            >
              <input type="number" inputmode="numeric" name="slaLowHours" min="1" max="720" value={@app.sla_low_hours} />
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
                value={@app.sla_normal_hours}
              />
            </.field>
          </div>
        </.adm_section>

        <.adm_section id="app-github" title={tx("GitHub-Eskalation", "GitHub escalation")}>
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
            id={"app-github-repo-#{@app.id}"}
            name="githubRepo"
            value={@app.github_repo}
            label={tx("GitHub-Repository", "GitHub repository")}
            optional={tx("optional", "optional")}
            repos={@github_repos}
            reload="github_repos_reload"
            locale={@locale}
          />
          <details id={"app-#{@app.id}-pat"} class="admTech admLegacy" phx-mounted={JS.ignore_attributes("open")}>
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
                configured={@app.github_token_encrypted not in [nil, ""]}
                placeholder="github_pat_…"
                clear_name="clearGithubToken"
                clear_label={tx("Gespeicherten Token entfernen", "Remove stored token")}
              />
            </div>
          </details>
        </.adm_section>

        <div class="admSaveBar">
          <button class="button" type="submit">{tx("„%{name}“ speichern", "Save “%{name}”", name: @app.name)}</button>
        </div>
      </form>
    </Layouts.settings>
    """
  end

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
          "Review-Verarbeitung, KI-Kontext, Freigaben und Eskalationen pro App. Apps kommen aus deinen Store-Konten; reine Android-Apps legst du unten an.",
          "Review handling, AI context, approvals and escalations per app. Apps come from your store accounts; add Android-only apps below."
        )
      }
    >
      <.adm_section
        flush
        title={tx("Deine Apps", "Your apps")}
        description={tx("Zum Konfigurieren eine App öffnen.", "Open an app to configure it.")}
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
            <.link_row :for={app <- @apps} id={"app-#{app.id}"} navigate={~p"/apps/#{app.id}"}>
              <:title>{app.name}</:title>
              <:meta><span class="admMono">{identifier(app)}</span>{meta_rest(app, @locale)}</:meta>
              <:status>
                <.status_pill tone={elem(status(app, @apple_connections, @google_connections, @locale), 0)}>
                  {elem(status(app, @apple_connections, @google_connections, @locale), 1)}
                </.status_pill>
              </:status>
            </.link_row>
          </div>
        <% else %>
          <.empty_state title={tx("Noch keine Apps", "No apps yet")}>
            {tx(
              "Verbinde ein Store-Konto und rufe dort die Apps ab, oder lege unten eine reine Android-App an.",
              "Connect a store account and fetch its apps there, or add an Android-only app below."
            )}
            <.link navigate="/stores" style="color: var(--accent); font-weight: 650">{tx(
              "Zu den Store-Konten",
              "Go to the store accounts"
            )}</.link>
          </.empty_state>
        <% end %>
      </.adm_section>

      <.adm_section
        id="add-android-app"
        title={tx("Android-App hinzufügen", "Add Android app")}
        description={
          tx(
            "Für Apps, die nur bei Google Play gelistet sind. Gibt es die App auch im App Store, trägst du den Package-Namen stattdessen auf der Seite der App unter „Stores“ ein.",
            "For apps listed only on Google Play. If the app is also on the App Store, enter the package name on the app's page under “Stores” instead."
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
            {tx("Verbinde zuerst ein Google-Play-Konto.", "Connect a Google Play account first.")}
            <.link navigate="/stores/new?store=google" style="color: var(--accent); font-weight: 650">{tx(
              "Google-Play-Konto verbinden",
              "Connect a Google Play account"
            )}</.link>
          </.empty_state>
        <% end %>
      </.adm_section>
    </Layouts.settings>
    """
  end

  defp app_tone(:ok), do: "good"
  defp app_tone(:error), do: "bad"
  defp app_tone(:pending), do: "info"
  defp app_tone(_), do: "neutral"

  defp app_state_text(:ok), do: {"Aktiv", "Active"}
  defp app_state_text(:pending), do: {"Erster Abruf läuft", "First fetch pending"}
  defp app_state_text(:error), do: {"Abruf fehlgeschlagen", "Fetching failed"}
  defp app_state_text(:off), do: {"Pausiert", "Paused"}
  defp app_state_text(:none), do: {"Nicht verknüpft", "Not linked"}

  # State of the app in one store, `:off` while the account serving it is disabled.
  defp store_state(store, connections, connection_id, app) do
    case Enum.find(connections, &(&1.id == connection_id)) do
      nil -> if store == :apple, do: Data.apple_app_state(app), else: Data.google_app_state(app)
      connection -> Data.account_app_state(%{store: store, enabled: connection.enabled}, app)
    end
  end

  attr :app, :map, required: true
  attr :apps, :list, required: true
  attr :apple_connections, :list, required: true
  attr :google_connections, :list, required: true
  attr :locale, :string, required: true

  # Which store accounts serve the app; the Google Play mapping and the merge of an Android-only app live here.
  defp stores_section(assigns) do
    app = assigns.app

    assigns =
      assign(assigns,
        apple: app.connection_id && Enum.find(assigns.apple_connections, &(&1.id == app.connection_id)),
        apple_state: store_state(:apple, assigns.apple_connections, app.connection_id, app),
        google_state: store_state(:google, assigns.google_connections, app.google_play_connection_id, app),
        android_only: AppMerge.android_only?(app)
      )

    ~H"""
    <.adm_section
      id="stores"
      title="Stores"
      description={
        tx(
          "In welchen Stores die App verknüpft ist und über welches Konto ihre Reviews kommen.",
          "Which stores the app is linked in and through which account its reviews come."
        )
      }
    >
      <div class="stAppStores">
        <div class="stAppStore" id="app-store-apple">
          <div class="stAppStoreHead">
            <strong>App Store</strong>
            <.status_pill tone={app_tone(@apple_state)}>{pair(app_state_text(@apple_state), @locale)}</.status_pill>
          </div>
          <%= if @apple do %>
            <p class="fieldHint">
              {tx("Konto", "Account")}
              <.link navigate={"/stores/apple/#{@apple.id}"} class="link">{@apple.name}</.link>
              <%= if @app.bundle_id do %>
                · <span class="admMono">{@app.bundle_id}</span>
              <% end %>
            </p>
            <p class="fieldHint">
              {tx(
                "App-Store-Apps kommen automatisch aus dem verbundenen Konto; hier gibt es nichts einzustellen.",
                "App Store apps come from the connected account automatically; there is nothing to set here."
              )}
            </p>
          <% else %>
            <p class="fieldHint">
              {if @android_only,
                do:
                  tx(
                    "Diese App gibt es bisher nur bei Google Play. Gibt es sie auch für iOS, führe sie unten mit der iOS-App zusammen.",
                    "So far this app exists only on Google Play. If it is also available for iOS, merge it into the iOS app below."
                  ),
                else: tx("Nicht mit einem App-Store-Konto verknüpft.", "Not linked with an App Store account.")}
            </p>
          <% end %>
        </div>

        <form class="stAppStore admForm" phx-submit="save_google_app" id={"gp-app-form-#{@app.id}"}>
          <div class="stAppStoreHead">
            <strong>Google Play</strong>
            <.status_pill tone={app_tone(@google_state)}>{pair(app_state_text(@google_state), @locale)}</.status_pill>
          </div>
          <%= if @google_connections == [] do %>
            <p class="fieldHint">
              {tx("Noch kein Google-Play-Konto verbunden.", "No Google Play account connected yet.")}
              <.link navigate="/stores/new?store=google" class="link">{tx("Konto verbinden", "Connect account")}</.link>
            </p>
          <% else %>
            <div :if={@app.google_last_error} class="notice warn" role="status">
              <p>
                {tx(
                  "Der letzte Abruf ist fehlgeschlagen. Prüfe den Package-Namen und ob der Service-Account in der Play Console Zugriff auf diese App hat.",
                  "The last fetch failed. Check the package name and whether the service account can access this app in the Play Console."
                )}
              </p>
              <details class="admTech" id={"gp-app-#{@app.id}-error"} phx-mounted={JS.ignore_attributes("open")}>
                <summary>{tx("Technische Details", "Technical details")}</summary><pre>{@app.google_last_error}</pre>
              </details>
            </div>
            <div class="admGrid2">
              <.field label={tx("Google-Play-Konto", "Google Play account")}>
                <select name="googleConnectionId">
                  <option value="">{tx("Keine", "None")}</option>
                  <option :for={c <- @google_connections} value={c.id} selected={c.id == @app.google_play_connection_id}>
                    {c.name}{if !c.enabled, do: " (#{tx("deaktiviert", "disabled")})"}
                  </option>
                </select>
              </.field>
              <.field
                label={tx("Package-Name", "Package name")}
                hint={
                  tx(
                    "Die Kennung der App bei Google Play, z. B. com.example.app.",
                    "The app's identifier on Google Play, e.g. com.example.app."
                  )
                }
                error={tx("Format: com.example.app", "Format: com.example.app")}
              >
                <input
                  name="packageName"
                  value={@app.google_package_name}
                  pattern="[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+"
                  placeholder="com.example.app"
                  autocapitalize="none"
                  autocomplete="off"
                  spellcheck="false"
                  class="admMono"
                />
              </.field>
            </div>
            <.check_field
              name="enabled"
              label={tx("Google-Play-Reviews abfragen", "Fetch Google Play reviews")}
              description={tx("Braucht ein Konto und den Package-Namen.", "Needs an account and the package name.")}
              checked={@app.google_play_enabled}
            />
            <div class="admRowActions">
              <button
                :if={@app.google_play_connection_id && @app.google_package_name}
                class="button secondary"
                name="intent"
                value="test"
                type="submit"
              >{tx("Verbindung testen", "Test connection")}</button>
              <button class="button" type="submit" name="intent" value="save">{tx(
                "Google Play speichern",
                "Save Google Play"
              )}</button>
            </div>
          <% end %>
        </form>
      </div>
    </.adm_section>

    <.merge_section :if={@android_only} app={@app} apps={@apps} />
    """
  end

  attr :app, :map, required: true
  attr :apps, :list, required: true

  # Page of an Android-only app: merge it into any app without a Google Play package name.
  defp merge_section(assigns) do
    assigns =
      assign(assigns,
        candidates: AppMerge.candidates(assigns.apps, assigns.app),
        suggested: AppMerge.suggested_target(assigns.apps, assigns.app)
      )

    ~H"""
    <.adm_section
      :if={@candidates != []}
      id="gp-app-merge"
      title={tx("Mit einer anderen App zusammenführen", "Merge with another app")}
      description={
        tx(
          "Gibt es diese App auch für iOS? Dann führe sie mit der iOS-App zusammen: Reviews, Verkaufs- und Analysedaten gehen auf die gewählte App über, die Google-Play-Zuordnung auch. Bei Überschneidungen (z. B. Health-Score) bleiben die Werte der gewählten App, ebenso deren Zugriffsrechte.",
          "Does this app exist for iOS as well? Then merge it into the iOS app: reviews, sales and analytics data move to the selected app, as does the Google Play mapping. Where both have a value (e.g. health score) the selected app's value stays, as do its access rights."
        )
      }
    >
      <form class="admForm admStack" id={"gp-app-merge-form-#{@app.id}"} phx-submit="merge_app">
        <.field label={tx("Zusammenführen mit", "Merge into")}>
          <select name="targetId" required>
            <option :if={is_nil(@suggested)} value="">{tx("App auswählen …", "Select an app …")}</option>
            <option :for={c <- @candidates} value={c.id} selected={@suggested && c.id == @suggested.id}>
              {c.name}{if c.bundle_id, do: " · #{c.bundle_id}"}
            </option>
          </select>
        </.field>
        <div class="admRowActions">
          <button
            class="button"
            type="submit"
            data-confirm={
              tx(
                "„%{source}“ mit der gewählten App zusammenführen? Die Android-App wird dabei entfernt. Das lässt sich nicht rückgängig machen.",
                "Merge “%{source}” into the selected app? The Android app is removed. This cannot be undone.",
                source: @app.name
              )
            }
          >{tx("Zusammenführen", "Merge")}</button>
        </div>
      </form>
    </.adm_section>
    """
  end
end
