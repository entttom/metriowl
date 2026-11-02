defmodule ReviewRelayWeb.SettingsLive.GooglePlay do
  @moduledoc "Google Play settings `/settings/google-play` (`src/app/settings/google-play/page.tsx`): service accounts and app mapping."
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.ReviewComponents
  import ReviewRelayWeb.ReviewsLive.Helpers

  alias ReviewRelay.Reviews.AppSettings
  alias ReviewRelayWeb.Format

  @impl true
  def mount(_params, _session, socket),
    do: {:ok, socket |> assign(page_title: "Google Play") |> ReviewRelayWeb.StepUpGuard.assign_state() |> load()}

  defp load(socket) do
    actor = actor(socket)
    assign(socket, connections: AppSettings.google_connections(actor), apps: AppSettings.apps(actor))
  end

  @impl true
  # Security review finding 4: the service-account key is a store credential.
  def handle_event("save_connection", params, socket) do
    ReviewRelayWeb.StepUpGuard.run(socket, params, fn socket ->
      {:noreply, socket |> result(AppSettings.save_google_connection(actor(socket), params)) |> load()}
    end)
  end

  def handle_event("delete_connection", %{"connection_id" => id}, socket) do
    {:noreply, socket |> result(AppSettings.delete_google_connection(actor(socket), id)) |> load()}
  end

  def handle_event("save_app", %{"intent" => "test"} = params, socket) do
    {:noreply, socket |> result(AppSettings.test_google(actor(socket), params)) |> load()}
  end

  def handle_event("save_app", params, socket) do
    {:noreply, socket |> result(AppSettings.save_google_app(actor(socket), params)) |> load()}
  end

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        failing: Enum.count(assigns.connections, &(&1.enabled and &1.last_error)),
        mapped: Enum.count(assigns.apps, & &1.google_play_enabled)
      )

    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title="Google Play"
      description={
        tx(
          "Verbinde einen Google-Play-Service-Account und ordne Apps ihren Package-Namen zu.",
          "Connect a Google Play service account and map apps to their package names."
        )
      }
    >
      <:actions>
        <.link class="button secondary" navigate="/apps#add-android-app">{tx("Android-App hinzufügen", "Add Android app")}</.link>
      </:actions>

      <.adm_section
        id="connections"
        flush
        title={tx("Service-Accounts", "Service accounts")}
        description={
          tx(
            "Zugangsdaten aus der Google Cloud Console; werden verschlüsselt gespeichert.",
            "Credentials from the Google Cloud Console; stored encrypted."
          )
        }
      >
        <:status>
          <%= cond do %>
            <% @failing > 0 -> %>
              <.status_pill tone="bad">{tx("Fehler", "Error")}</.status_pill>
            <% @connections != [] -> %>
              <.status_pill tone="good">{tx("Verbunden", "Connected")}</.status_pill>
            <% true -> %>
              <.status_pill tone="neutral">{tx("Nicht eingerichtet", "Not configured")}</.status_pill>
          <% end %>
        </:status>
        <%= if @connections != [] do %>
          <div class="admList">
            <details :for={c <- @connections} class="admDisclosure" id={"gp-connection-#{c.id}"}>
              <summary>
                <span class="admRowMain">
                  <span class="admRowTitle">
                    {c.name}
                    <%= cond do %>
                      <% !c.enabled -> %>
                        <.status_pill>{tx("Deaktiviert", "Disabled")}</.status_pill>
                      <% c.last_error -> %>
                        <.status_pill tone="bad">{tx("Fehler", "Error")}</.status_pill>
                      <% true -> %>
                        <.status_pill tone="good">{tx("Aktiv", "Active")}</.status_pill>
                    <% end %>
                  </span>
                  <span class="admRowMeta">{tx("Service-Account", "Service account")} · {assigned_label(
                    Enum.count(@apps, &(&1.google_play_connection_id == c.id)),
                    @locale
                  )}</span>
                </span>
                <span class="admSummaryEnd"><span class="fieldHint">{tx("Bearbeiten", "Edit")}</span><span
                  class="admChevron"
                  aria-hidden="true"
                ></span></span>
              </summary>
              <div class="admDisclosureBody">
                <details :if={c.last_error} class="admTech">
                  <summary>{tx("Letzten Verbindungsfehler anzeigen", "Show last connection error")}</summary><pre>{c.last_error}</pre>
                </details>
                <form class="admForm" phx-submit="save_connection" id={"gp-form-#{c.id}"}>
                  <input type="hidden" name="connectionId" value={c.id} />
                  <.field label={tx("Name", "Name")} error={tx("Bitte einen Namen eingeben.", "Please enter a name.")}>
                    <input name="name" required maxlength="100" value={c.name} autocomplete="off" />
                  </.field>
                  <.secret_field
                    locale={@locale}
                    label={tx("Service-Account-JSON", "Service account JSON")}
                    name="serviceAccountJson"
                    configured
                    multiline
                    placeholder={~s({"client_email":"…","private_key":"…"})}
                  />
                  <.check_field
                    name="enabled"
                    label={tx("Aktiv", "Active")}
                    description={
                      tx("Deaktivierte Verbindungen werden nicht abgefragt.", "Disabled connections are not polled.")
                    }
                    checked={c.enabled}
                  />
                  <ReviewRelayWeb.SecurityComponents.step_up_fields
                    actor={@current_actor}
                    locale={@locale}
                    active={@step_up_active}
                  />
                  <div class="admRowActions"><button class="button" type="submit">{tx("Speichern", "Save")}</button></div>
                </form>
                <div class="admDangerRow admDangerInline">
                  <div>
                    <strong>{tx("Verbindung löschen", "Delete connection")}</strong>
                    <p class="fieldHint">
                      {if Enum.any?(@apps, &(&1.google_play_connection_id == c.id)),
                        do:
                          tx(
                            "Noch %{count} App(s) zugeordnet. Ordne sie unten unter „Apps zuordnen“ neu zu oder deaktiviere die Verbindung stattdessen.",
                            "Still assigned to %{count} app(s). Reassign them under “Map apps” below or disable the connection instead.",
                            count: Enum.count(@apps, &(&1.google_play_connection_id == c.id))
                          ),
                        else:
                          tx(
                            "Entfernt die Verbindung und die gespeicherten Zugangsdaten endgültig.",
                            "Permanently removes the connection and its stored credentials."
                          )}
                    </p>
                  </div>
                  <button
                    :if={not Enum.any?(@apps, &(&1.google_play_connection_id == c.id))}
                    type="button"
                    class="button danger"
                    phx-click="delete_connection"
                    phx-value-connection_id={c.id}
                    data-confirm={delete_confirm(c.name)}
                  >{tx("Löschen", "Delete")}</button>
                </div>
              </div>
            </details>
          </div>
        <% else %>
          <.empty_state title={tx("Noch keine Google-Play-Verbindung", "No Google Play connection yet")}>
            {tx(
              "Ohne Service-Account kann ReviewRelay keine Google-Play-Reviews abrufen. Lege unten eine Verbindung an.",
              "Without a service account ReviewRelay cannot fetch Google Play reviews. Add a connection below."
            )}
          </.empty_state>
        <% end %>
        <details class="admDisclosure admAdd" open={@connections == []}>
          <summary>
            <span class="admAddLabel">{tx("Verbindung hinzufügen", "Add connection")}</span><span
              class="admChevron"
              aria-hidden="true"
            ></span>
          </summary>
          <form class="admDisclosureBody" phx-submit="save_connection" id="gp-create-form">
            <ReviewRelayWeb.SetupGuide.google_play id="gp-guide" onboarding={false} />
            <.field label={tx("Name", "Name")} error={tx("Bitte einen Namen eingeben.", "Please enter a name.")}>
              <input name="name" required maxlength="100" autocomplete="off" />
            </.field>
            <.field
              label={tx("Service-Account-JSON", "Service account JSON")}
              hint={
                tx(
                  "Aus der Google Cloud Console. Muss client_email und private_key enthalten; wird verschlüsselt gespeichert.",
                  "From the Google Cloud Console. Must contain client_email and private_key; stored encrypted."
                )
              }
              error={tx("Bitte den JSON-Inhalt einfügen.", "Please paste the JSON contents.")}
            >
              <textarea
                name="serviceAccountJson"
                required
                placeholder={~s({"client_email":"…","private_key":"…"})}
                autocomplete="off"
                spellcheck="false"
                class="admMono"
              ></textarea>
            </.field>
            <.check_field name="enabled" label={tx("Aktiv", "Active")} checked />
            <ReviewRelayWeb.SecurityComponents.step_up_fields
              actor={@current_actor}
              locale={@locale}
              active={@step_up_active}
            />
            <div class="admRowActions">
              <button class="button" type="submit">{txc("button", "Verbindung anlegen", "Add connection")}</button>
            </div>
          </form>
        </details>
      </.adm_section>

      <.adm_section
        id="map-apps"
        flush
        title={tx("Apps zuordnen", "Map apps")}
        description={
          tx(
            "Pro App: Verbindung, Package-Name und ob Google-Play-Reviews abgefragt werden.",
            "Per app: connection, package name and whether Google Play reviews are polled."
          )
        }
      >
        <:status :if={@apps != []}>
          <.status_pill tone={if @mapped > 0, do: "good", else: "neutral"}>
            {tx("%{mapped} von %{total} aktiv", "%{mapped} of %{total} active", mapped: @mapped, total: length(@apps))}
          </.status_pill>
        </:status>
        <%= if @apps != [] do %>
          <div class="admList">
            <details :for={app <- @apps} class="admDisclosure" id={"gp-app-#{app.id}"}>
              <summary>
                <span class="admRowMain">
                  <span class="admRowTitle">
                    {app.name}
                    <%= cond do %>
                      <% app.google_last_error -> %>
                        <.status_pill tone="bad">{tx("Fehler", "Error")}</.status_pill>
                      <% app.google_play_enabled -> %>
                        <.status_pill tone="good">{tx("Aktiv", "Active")}</.status_pill>
                      <% true -> %>
                        <.status_pill>{tx("Nicht verbunden", "Not connected")}</.status_pill>
                    <% end %>
                  </span>
                  <span class="admRowMeta">
                    <%= if app.google_package_name do %>
                      <span class="admMono">{app.google_package_name}</span>
                    <% else %>
                      {tx("Kein Package-Name", "No package name")}
                    <% end %>
                    {if app.google_last_polled_at,
                      do:
                        " · #{tx("Letzte Synchronisierung", "Last sync")} #{Format.date_time(app.google_last_polled_at, @locale)}"}
                  </span>
                </span>
                <span class="admChevron" aria-hidden="true"></span>
              </summary>
              <form class="admDisclosureBody" phx-submit="save_app" id={"gp-app-form-#{app.id}"}>
                <input type="hidden" name="appId" value={app.id} />
                <div class="admGrid2">
                  <.field label={tx("Google-Verbindung", "Google connection")}>
                    <select name="googleConnectionId">
                      <option value="">{tx("Keine", "None")}</option>
                      <option :for={c <- @connections} value={c.id} selected={c.id == app.google_play_connection_id}>
                        {c.name}
                      </option>
                    </select>
                  </.field>
                  <.field
                    label={tx("Package-Name", "Package name")}
                    error={tx("Format: com.example.app", "Format: com.example.app")}
                  >
                    <input
                      name="packageName"
                      value={app.google_package_name}
                      pattern="[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+"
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
                  label={tx("Google-Play-Reviews abfragen", "Poll Google Play reviews")}
                  description={tx("Erfordert Verbindung und Package-Name.", "Requires a connection and package name.")}
                  checked={app.google_play_enabled}
                />
                <details :if={app.google_last_error} class="admTech">
                  <summary>{tx("Letzten App-Fehler anzeigen", "Show last app error")}</summary><pre>{app.google_last_error}</pre>
                </details>
                <div class="admRowActions">
                  <button class="button" type="submit" name="intent" value="save">{tx("Speichern", "Save")}</button>
                  <button
                    :if={app.google_play_connection_id && app.google_package_name}
                    class="button secondary"
                    name="intent"
                    value="test"
                    type="submit"
                  >{tx("Verbindung testen", "Test connection")}</button>
                </div>
              </form>
            </details>
          </div>
        <% else %>
          <.empty_state title={tx("Noch keine Apps", "No apps yet")}>
            {tx(
              "Apps kommen aus App Store Connect oder werden als reine Android-App angelegt.",
              "Apps come from App Store Connect or are added as Android-only apps."
            )}
            <.link class="link" navigate="/apps#add-android-app">{tx("Android-App hinzufügen", "Add Android app")}</.link>
          </.empty_state>
        <% end %>
      </.adm_section>
    </Layouts.settings>
    """
  end

  defp assigned_label(1, locale), do: ReviewRelayWeb.I18n.tr(locale, "1 App", "1 app")
  defp assigned_label(count, locale), do: ReviewRelayWeb.I18n.tr(locale, "#{count} Apps", "#{count} apps")

  defp delete_confirm(name),
    do:
      tx(
        "Google-Play-Verbindung „%{name}“ endgültig löschen?",
        "Permanently delete the Google Play connection “%{name}”?",
        name: name
      )
end
