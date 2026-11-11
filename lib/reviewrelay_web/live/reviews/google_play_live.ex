defmodule ReviewRelayWeb.SettingsLive.GooglePlay do
  @moduledoc """
  Google Play settings (`src/app/settings/google-play/page.tsx`): `/settings/google-play` lists the service accounts
  (and adds one) and the app mapping; `/settings/google-play/connections/:id` is the page of one service account,
  `/settings/google-play/apps/:id` the Google Play mapping of one app. The page of a service account can load the
  apps it may access from Google Play (`GooglePlay.list_apps/2`) and add or map the selected ones
  (`AndroidApps.import_discovered/3`). Both run in `start_async` tasks; a result is applied only while the page still
  shows the list it belongs to. An Android-only app can be merged into its iOS app (`AppMerge.merge/3`): the list
  suggests pairs of the same product, the page of an Android-only app offers every possible target.
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.ReviewComponents
  import ReviewRelayWeb.ReviewsLive.Helpers

  alias ReviewRelay.Reviews.{AndroidApps, AppMerge, AppSettings, GooglePlay}
  alias ReviewRelayWeb.Format

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(connection_id: nil, app_id: nil, discovery: nil, importing: nil)
     |> ReviewRelayWeb.StepUpGuard.assign_state()
     |> load()}
  end

  @impl true
  def handle_params(%{"id" => id}, _uri, %{assigns: %{live_action: :connection}} = socket) do
    socket =
      socket
      |> assign(connection_id: id, app_id: nil)
      |> then(
        &if(&1.assigns.discovery && &1.assigns.discovery.connection_id != id, do: assign(&1, discovery: nil), else: &1)
      )
      |> assign_entry()

    case socket.assigns.connection do
      nil -> raise ReviewRelayWeb.ReviewsLive.NotFoundError
      connection -> {:noreply, assign(socket, page_title: connection.name)}
    end
  end

  def handle_params(%{"id" => id}, _uri, %{assigns: %{live_action: :app}} = socket) do
    socket = socket |> assign(connection_id: nil, app_id: id) |> assign_entry()

    case socket.assigns.app do
      nil -> raise ReviewRelayWeb.ReviewsLive.NotFoundError
      app -> {:noreply, assign(socket, page_title: app.name)}
    end
  end

  def handle_params(_params, _uri, socket),
    do: {:noreply, socket |> assign(connection_id: nil, app_id: nil, page_title: "Google Play") |> assign_entry()}

  # The entry of this subpage was removed meanwhile (other tab, other admin): back to the list instead of showing
  # the list under the entry's address.
  defp leave_if_gone(%{assigns: %{connection_id: id, connection: nil}} = socket) when is_binary(id),
    do: push_navigate(socket, to: "/settings/google-play")

  defp leave_if_gone(%{assigns: %{app_id: id, app: nil}} = socket) when is_binary(id),
    do: push_navigate(socket, to: "/settings/google-play")

  defp leave_if_gone(socket), do: socket

  # The service account or app of the subpage, picked from the (tenant-scoped) lists.
  defp assign_entry(socket) do
    %{connection_id: connection_id, app_id: app_id, connections: connections, apps: apps} = socket.assigns

    assign(socket,
      connection: connection_id && Enum.find(connections, &(&1.id == connection_id)),
      app: app_id && Enum.find(apps, &(&1.id == app_id))
    )
  end

  defp load(socket) do
    actor = actor(socket)
    assign(socket, connections: AppSettings.google_connections(actor), apps: AppSettings.apps(actor))
  end

  @impl true
  # Security review finding 4: the service-account key is a store credential.
  def handle_event("save_connection", params, socket) do
    ReviewRelayWeb.StepUpGuard.run(socket, params, fn socket ->
      saved = AppSettings.save_google_connection(actor(socket), params)

      # A new connection came from the "add" form of the list: it is emptied (the pasted key must not linger).
      socket =
        if match?({:ok, _}, saved) and params["connectionId"] in [nil, ""],
          do: ReviewRelayWeb.FormReset.reset(socket, "gp-create-form"),
          else: socket

      {:noreply, socket |> result(saved) |> load() |> assign_entry() |> leave_if_gone()}
    end)
  end

  # After a delete the subpage is gone: back to the list with the flash.
  def handle_event("delete_connection", %{"connection_id" => id}, socket) do
    case AppSettings.delete_google_connection(actor(socket), id) do
      {:ok, _} = ok -> {:noreply, socket |> result(ok) |> push_navigate(to: ~p"/settings/google-play")}
      error -> {:noreply, socket |> result(error) |> load() |> assign_entry() |> leave_if_gone()}
    end
  end

  def handle_event("save_app", %{"intent" => "test"} = params, socket) do
    {:noreply,
     socket |> result(AppSettings.test_google(actor(socket), params)) |> load() |> assign_entry() |> leave_if_gone()}
  end

  def handle_event("save_app", params, socket) do
    {:noreply,
     socket |> result(AppSettings.save_google_app(actor(socket), params)) |> load() |> assign_entry() |> leave_if_gone()}
  end

  # From the page of the Android-only app the merged (target) app's page follows, since the source is gone; from the
  # list the list stays with the next suggestions.
  def handle_event("merge_app", %{"sourceId" => source_id, "targetId" => target_id}, socket) do
    case AppMerge.merge(actor(socket), source_id, target_id) do
      {:ok, _} = ok when socket.assigns.app_id == source_id ->
        {:noreply, socket |> result(ok) |> push_navigate(to: ~p"/settings/google-play/apps/#{target_id}")}

      {:ok, _} = ok ->
        {:noreply, socket |> result(ok) |> load() |> assign_entry()}

      error ->
        {:noreply, socket |> result(error) |> load() |> assign_entry() |> leave_if_gone()}
    end
  end

  # The suggestion buttons send `phx-value-*` (lower-case attribute names).
  def handle_event("merge_app", %{"source_id" => source_id, "target_id" => target_id}, socket),
    do: handle_event("merge_app", %{"sourceId" => source_id, "targetId" => target_id}, socket)

  def handle_event("merge_app", _params, socket), do: {:noreply, socket}

  # Discovery state of the connection page: nil (not loaded), or %{connection_id, state: :loading |
  # {:ok, discovered, planned} | {:error, %UserError{}}, import_ref: nil | reference}. Leaving the connection page
  # (other connection, list) drops it, so a late result of that page finds no matching state and is ignored.
  def handle_event(
        "discover_apps",
        _params,
        %{assigns: %{importing: %{connection_id: id}, connection: %{id: id}}} = socket
      ),
      do: {:noreply, socket}

  def handle_event("discover_apps", _params, %{assigns: %{connection: %{id: connection_id}}} = socket) do
    tenant_id = tenant_id(socket)

    {:noreply,
     socket
     |> assign(discovery: %{connection_id: connection_id, state: :loading, import_ref: nil})
     |> start_async(:discover_apps, fn -> {connection_id, GooglePlay.list_apps(tenant_id, connection_id)} end)}
  end

  def handle_event("discover_apps", _params, socket), do: {:noreply, socket}

  # The import runs in a task: `AndroidApps.import_discovered/3` loads the list from Google again (up to 20 pages),
  # which must not block this page. Only the package names come from the form; names and the "really listed" check
  # come from that fresh, server-side list. One import at a time per page.
  def handle_event("import_discovered", _params, %{assigns: %{importing: %{}}} = socket), do: {:noreply, socket}

  def handle_event(
        "import_discovered",
        params,
        %{assigns: %{connection: %{id: connection_id}, discovery: %{connection_id: connection_id} = discovery}} =
          socket
      ) do
    selected = params |> Map.get("packages", []) |> List.wrap()
    actor = actor(socket)
    ref = make_ref()

    {:noreply,
     socket
     |> assign(
       importing: %{ref: ref, connection_id: connection_id},
       discovery: %{discovery | import_ref: ref}
     )
     |> start_async(:import_discovered, fn -> AndroidApps.import_discovered(actor, connection_id, selected) end)}
  end

  def handle_event("import_discovered", _params, socket), do: {:noreply, socket}

  @impl true
  def handle_async(:discover_apps, {:ok, {connection_id, outcome}}, socket) do
    if socket.assigns.discovery && socket.assigns.discovery.connection_id == connection_id do
      state =
        case outcome do
          {:ok, discovered} -> {:ok, discovered, AndroidApps.plan_discovered(tenant_id(socket), discovered)}
          {:error, %ReviewRelay.UserError{} = error} -> {:error, error}
        end

      {:noreply, assign(socket, discovery: %{socket.assigns.discovery | state: state})}
    else
      {:noreply, socket}
    end
  end

  def handle_async(:discover_apps, {:exit, _reason}, %{assigns: %{discovery: %{} = discovery}} = socket),
    do: {:noreply, assign(socket, discovery: %{discovery | state: {:error, GooglePlay.discovery_error(:failed)}})}

  def handle_async(:discover_apps, _result, socket), do: {:noreply, socket}

  # The result is applied only while the page still shows the list the import was started from (same connection,
  # not reloaded). Otherwise only the app lists are refreshed (the import did happen), without a message.
  def handle_async(:import_discovered, result, %{assigns: %{importing: %{ref: ref, connection_id: id}}} = socket) do
    current? =
      socket.assigns.connection_id == id and
        match?(%{connection_id: ^id, import_ref: ^ref}, socket.assigns.discovery)

    socket = socket |> assign(importing: nil) |> load() |> assign_entry()

    if current? do
      socket = update(socket, :discovery, &%{&1 | import_ref: nil})

      case result do
        {:ok, {:ok, counts}} ->
          {:noreply, socket |> flash(:info, import_summary(counts)) |> replan()}

        {:ok, {:error, %ReviewRelay.UserError{} = error}} ->
          {:noreply, socket |> result({:error, error}) |> leave_if_gone()}

        {:exit, _reason} ->
          {:noreply,
           socket
           |> flash(
             :error,
             {"Die Apps konnten nicht hinzugefügt werden. Bitte erneut versuchen.",
              "The apps could not be added. Please try again."}
           )
           |> leave_if_gone()}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_async(:import_discovered, _result, socket), do: {:noreply, socket}

  # After an import the loaded list stays and shows the new state of each app.
  defp replan(%{assigns: %{discovery: %{state: {:ok, discovered, _planned}} = discovery}} = socket) do
    planned = AndroidApps.plan_discovered(tenant_id(socket), discovered)
    assign(socket, discovery: %{discovery | state: {:ok, discovered, planned}})
  end

  defp replan(socket), do: socket

  defp import_summary(%{created: created, mapped: mapped, skipped: skipped}) do
    {"#{created} angelegt, #{mapped} zugeordnet, #{skipped} übersprungen.",
     "#{created} added, #{mapped} mapped, #{skipped} skipped."}
  end

  defp assigned_count(apps, connection), do: Enum.count(apps, &(&1.google_play_connection_id == connection.id))

  defp merge_confirm(source, target),
    do:
      tx(
        "„%{source}“ mit „%{target}“ zusammenführen? Reviews, Verkaufs- und Analysedaten der Android-App gehen auf „%{target}“ über, die Android-App wird entfernt. Das lässt sich nicht rückgängig machen.",
        "Merge “%{source}” into “%{target}”? Reviews, sales and analytics data of the Android app move to “%{target}”, the Android app is removed. This cannot be undone.",
        source: source.name,
        target: target.name
      )

  attr :apps, :list, required: true

  # Pairs of an Android-only app and the app of the same product (name or bundle id), one click each.
  defp merge_suggestions(assigns) do
    assigns = assign(assigns, pairs: AppMerge.suggestions(assigns.apps))

    ~H"""
    <.adm_section
      :if={@pairs != []}
      id="merge-suggestions"
      flush
      title={tx("Zusammengehörige Apps verknüpfen", "Link matching apps")}
      description={
        tx(
          "Diese Android-Apps gehören vermutlich zu einer vorhandenen App. Zusammengeführt zeigt eine App die Reviews und Daten aus App Store und Google Play.",
          "These Android apps probably belong to an existing app. Merged, one app shows the reviews and data from the App Store and Google Play."
        )
      }
    >
      <:status>
        <.status_pill tone="info">{length(@pairs)}</.status_pill>
      </:status>
      <ul class="admList">
        <li :for={{source, target} <- @pairs} class="admRow" id={"merge-suggestion-#{source.id}"}>
          <div class="admRowMain">
            <span class="admRowTitle">{source.name} → {target.name}</span>
            <span class="admRowMeta">
              <span class="admMono">{source.google_package_name}</span>
              <%= if target.bundle_id do %>
                · <span class="admMono">{target.bundle_id}</span>
              <% end %>
            </span>
          </div>
          <div class="admRowActions">
            <.link class="button secondary" navigate={~p"/settings/google-play/apps/#{source.id}"}>
              {tx("Andere App wählen", "Choose another app")}
            </.link>
            <button
              type="button"
              class="button"
              phx-click="merge_app"
              phx-value-source_id={source.id}
              phx-value-target_id={target.id}
              data-confirm={merge_confirm(source, target)}
            >{tx("Zusammenführen", "Merge")}</button>
          </div>
        </li>
      </ul>
    </.adm_section>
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
        <input type="hidden" name="sourceId" value={@app.id} />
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

  attr :connection, :map, required: true

  defp connection_status(assigns) do
    ~H"""
    <%= cond do %>
      <% !@connection.enabled -> %>
        <.status_pill>{tx("Deaktiviert", "Disabled")}</.status_pill>
      <% @connection.last_error -> %>
        <.status_pill tone="bad">{tx("Fehler", "Error")}</.status_pill>
      <% true -> %>
        <.status_pill tone="good">{tx("Verbunden", "Connected")}</.status_pill>
    <% end %>
    """
  end

  attr :app, :map, required: true

  defp app_status(assigns) do
    ~H"""
    <%= cond do %>
      <% @app.google_last_error -> %>
        <.status_pill tone="bad">{tx("Fehler", "Error")}</.status_pill>
      <% @app.google_play_enabled -> %>
        <.status_pill tone="good">{tx("Aktiv", "Active")}</.status_pill>
      <% true -> %>
        <.status_pill>{tx("Nicht verbunden", "Not connected")}</.status_pill>
    <% end %>
    """
  end

  attr :connection, :map, required: true
  attr :discovery, :map, default: nil
  attr :importing, :map, default: nil, doc: "nil or %{ref, connection_id} of the import that is running"
  attr :locale, :string, default: "de"

  defp discovery_section(assigns) do
    assigns =
      assign(assigns,
        state: assigns.discovery && assigns.discovery.connection_id == assigns.connection.id && assigns.discovery.state,
        busy: assigns.importing != nil,
        importing_here: assigns.importing != nil and assigns.importing.connection_id == assigns.connection.id
      )

    ~H"""
    <.adm_section
      id="gp-connection-discover"
      title={tx("Apps von Google Play laden", "Load apps from Google Play")}
      description={
        tx(
          "Listet alle Apps, auf die dieser Service-Account in der Play Console Zugriff hat, und legt die ausgewählten an.",
          "Lists every app this service account can access in the Play Console and adds the selected ones."
        )
      }
    >
      <:action>
        <button
          id="gp-discover-button"
          type="button"
          class="button secondary"
          phx-click="discover_apps"
          disabled={!@connection.enabled or @state == :loading or @importing_here}
        >
          {if @state == :loading,
            do: tx("Apps werden geladen …", "Loading apps …"),
            else: tx("Apps von Google Play laden", "Load apps from Google Play")}
        </button>
      </:action>
      <%= case @state do %>
        <% {:ok, _discovered, []} -> %>
          <.empty_state
            compact
            title={tx("Keine Apps gefunden", "No apps found")}
            text={
              tx(
                "Der Service-Account hat in der Play Console noch keinen Zugriff auf Apps. Du kannst Apps weiterhin manuell per Package-Name anlegen.",
                "The service account has no access to any app in the Play Console yet. You can still add apps manually by package name."
              )
            }
          >
            <:action>
              <.link class="link" navigate="/apps#add-android-app">{tx("Android-App hinzufügen", "Add Android app")}</.link>
            </:action>
          </.empty_state>
        <% {:ok, _discovered, planned} -> %>
          <form
            class="admForm admStack"
            id="gp-discover-form"
            phx-submit="import_discovered"
            aria-busy={if @importing_here, do: "true"}
          >
            <fieldset class="admFieldset" id="gp-discover-apps" disabled={@busy}>
              <legend>{tx("Apps zum Hinzufügen auswählen", "Select the apps to add")}</legend>
              <div class="admCheckGroup">
                <.check_field
                  :for={entry <- planned}
                  name="packages[]"
                  value={entry.package_name}
                  label={"#{entry.display_name} · #{entry.package_name}"}
                  description={discovery_hint(entry.status)}
                  checked={!match?({:taken, _}, entry.status)}
                  disabled={match?({:taken, _}, entry.status)}
                />
              </div>
            </fieldset>
            <p :if={@busy and not @importing_here} class="fieldHint" id="gp-discover-busy">
              {tx(
                "Für einen anderen Service-Account werden gerade Apps hinzugefügt. Bitte kurz warten.",
                "Apps are being added for another service account right now. Please wait a moment."
              )}
            </p>
            <div class="admRowActions">
              <button
                id="gp-discover-submit"
                class="button"
                type="submit"
                disabled={@busy or Enum.all?(planned, &match?({:taken, _}, &1.status))}
                phx-disable-with={tx("Apps werden hinzugefügt …", "Adding apps …")}
              >
                {if @importing_here,
                  do: tx("Apps werden hinzugefügt …", "Adding apps …"),
                  else: tx("Ausgewählte hinzufügen", "Add selected")}
              </button>
            </div>
          </form>
        <% {:error, error} -> %>
          <div class="admStack" id="gp-discover-error">
            <.inline_error error={ReviewRelayWeb.I18n.error_message(error, @locale)} />
            <p class="fieldHint">
              {tx(
                "Du kannst Apps weiterhin manuell per Package-Name anlegen.",
                "You can still add apps manually by package name."
              )}
              <.link class="link" navigate="/apps#add-android-app">{tx("Android-App hinzufügen", "Add Android app")}</.link>
            </p>
          </div>
        <% _ -> %>
          <p class="fieldHint">
            {tx(
              "Erfordert die „Google Play Developer Reporting API“ im Google-Cloud-Projekt des Service-Accounts. Vorhandene Apps mit gleicher Bundle-ID werden zugeordnet statt doppelt angelegt.",
              "Requires the “Google Play Developer Reporting API” in the Google Cloud project of the service account. Existing apps with the same bundle ID are mapped instead of added twice."
            )}
          </p>
      <% end %>
    </.adm_section>
    """
  end

  defp discovery_hint(:new), do: tx("Wird als Android-App angelegt.", "Will be added as an Android app.")

  defp discovery_hint({:map, app}),
    do:
      tx("Wird der vorhandenen App „%{name}“ zugeordnet.", "Will be mapped to the existing app “%{name}”.",
        name: app.name
      )

  defp discovery_hint({:taken, app}),
    do: tx("Bereits angelegt: „%{name}“.", "Already added: “%{name}”.", name: app.name)

  defp last_sync(%{google_last_polled_at: nil}, _locale), do: nil

  defp last_sync(app, locale),
    do: "#{tx("Letzte Synchronisierung", "Last sync")} #{Format.date_time(app.google_last_polled_at, locale)}"

  @impl true
  def render(%{connection: %{}} = assigns) do
    assigns = assign(assigns, assigned: assigned_count(assigns.apps, assigns.connection))

    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={@connection.name}
      description={"#{tx("Service-Account", "Service account")} · #{assigned_label(@assigned, @locale)}"}
      back={%{href: ~p"/settings/google-play", label: "Google Play"}}
    >
      <:actions><.connection_status connection={@connection} /></:actions>

      <form class="admForm admStack" phx-submit="save_connection" id={"gp-form-#{@connection.id}"}>
        <input type="hidden" name="connectionId" value={@connection.id} />
        <.adm_section id="gp-connection-general" title={tx("Service-Account", "Service account")}>
          <details
            :if={@connection.last_error}
            id={"gp-connection-#{@connection.id}-error"}
            class="admTech"
            phx-mounted={JS.ignore_attributes("open")}
          >
            <summary>{tx("Letzten Verbindungsfehler anzeigen", "Show last connection error")}</summary><pre>{@connection.last_error}</pre>
          </details>
          <.field label={tx("Name", "Name")} error={tx("Bitte einen Namen eingeben.", "Please enter a name.")}>
            <input name="name" required maxlength="100" value={@connection.name} autocomplete="off" />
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
            description={tx("Deaktivierte Verbindungen werden nicht abgefragt.", "Disabled connections are not polled.")}
            checked={@connection.enabled}
          />
          <ReviewRelayWeb.SecurityComponents.step_up_fields
            actor={@current_actor}
            locale={@locale}
            active={@step_up_active}
          />
        </.adm_section>

        <div class="admSaveBar">
          <button class="button" type="submit">{tx("Speichern", "Save")}</button>
        </div>
      </form>

      <.discovery_section connection={@connection} discovery={@discovery} importing={@importing} locale={@locale} />

      <.adm_section id="gp-connection-delete" tone="danger" title={tx("Verbindung löschen", "Delete connection")}>
        <div class="admDangerRow">
          <div>
            <p class="fieldHint">
              {if @assigned > 0,
                do:
                  tx(
                    "Noch %{count} App(s) zugeordnet. Ordne sie unter „Apps zuordnen“ neu zu oder deaktiviere die Verbindung stattdessen.",
                    "Still assigned to %{count} app(s). Reassign them under “Map apps” or disable the connection instead.",
                    count: @assigned
                  ),
                else:
                  tx(
                    "Entfernt die Verbindung und die gespeicherten Zugangsdaten endgültig.",
                    "Permanently removes the connection and its stored credentials."
                  )}
            </p>
          </div>
          <button
            :if={@assigned == 0}
            type="button"
            class="button danger"
            phx-click="delete_connection"
            phx-value-connection_id={@connection.id}
            data-confirm={delete_confirm(@connection.name)}
          >{tx("Löschen", "Delete")}</button>
        </div>
      </.adm_section>
    </Layouts.settings>
    """
  end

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
      description={
        Enum.join(
          Enum.reject(
            [@app.google_package_name || tx("Kein Package-Name", "No package name"), last_sync(@app, @locale)],
            &is_nil/1
          ),
          " · "
        )
      }
      back={%{href: ~p"/settings/google-play", label: "Google Play"}}
    >
      <:actions><.app_status app={@app} /></:actions>

      <form class="admForm admStack" phx-submit="save_app" id={"gp-app-form-#{@app.id}"}>
        <input type="hidden" name="appId" value={@app.id} />
        <.adm_section
          id="gp-app-mapping"
          title="Google Play"
          description={
            tx(
              "Pro App: Verbindung, Package-Name und ob Google-Play-Reviews abgefragt werden.",
              "Per app: connection, package name and whether Google Play reviews are polled."
            )
          }
        >
          <details
            :if={@app.google_last_error}
            id={"gp-app-#{@app.id}-error"}
            class="admTech"
            phx-mounted={JS.ignore_attributes("open")}
          >
            <summary>{tx("Letzten App-Fehler anzeigen", "Show last app error")}</summary><pre>{@app.google_last_error}</pre>
          </details>
          <div class="admGrid2">
            <.field label={tx("Google-Verbindung", "Google connection")}>
              <select name="googleConnectionId">
                <option value="">{tx("Keine", "None")}</option>
                <option :for={c <- @connections} value={c.id} selected={c.id == @app.google_play_connection_id}>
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
            label={tx("Google-Play-Reviews abfragen", "Poll Google Play reviews")}
            description={tx("Erfordert Verbindung und Package-Name.", "Requires a connection and package name.")}
            checked={@app.google_play_enabled}
          />
        </.adm_section>

        <div class="admSaveBar">
          <button
            :if={@app.google_play_connection_id && @app.google_package_name}
            class="button secondary"
            name="intent"
            value="test"
            type="submit"
          >{tx("Verbindung testen", "Test connection")}</button>
          <button class="button" type="submit" name="intent" value="save">{tx("Speichern", "Save")}</button>
        </div>
      </form>

      <.merge_section :if={AppMerge.android_only?(@app)} app={@app} apps={@apps} />
    </Layouts.settings>
    """
  end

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
            <.link_row
              :for={c <- @connections}
              id={"gp-connection-#{c.id}"}
              navigate={~p"/settings/google-play/connections/#{c.id}"}
            >
              <:title>{c.name}</:title>
              <:meta>
                {tx("Service-Account", "Service account")} · {assigned_label(assigned_count(@apps, c), @locale)}
              </:meta>
              <:status><.connection_status connection={c} /></:status>
            </.link_row>
          </div>
        <% else %>
          <.empty_state title={tx("Noch keine Google-Play-Verbindung", "No Google Play connection yet")}>
            {tx(
              "Ohne Service-Account kann ReviewRelay keine Google-Play-Reviews abrufen. Lege unten eine Verbindung an.",
              "Without a service account ReviewRelay cannot fetch Google Play reviews. Add a connection below."
            )}
          </.empty_state>
        <% end %>
        <details
          id="gplay-add-1"
          class="admDisclosure admAdd"
          phx-mounted={JS.ignore_attributes("open")}
          open={@connections == []}
        >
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

      <.merge_suggestions apps={@apps} />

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
            <.link_row :for={app <- @apps} id={"gp-app-#{app.id}"} navigate={~p"/settings/google-play/apps/#{app.id}"}>
              <:title>{app.name}</:title>
              <:meta>
                {if AppMerge.android_only?(app), do: "#{tx("Nur Android", "Android only")} · "}
                <%= if app.google_package_name do %>
                  <span class="admMono">{app.google_package_name}</span>
                <% else %>
                  {tx("Kein Package-Name", "No package name")}
                <% end %>
                {if last_sync(app, @locale), do: " · #{last_sync(app, @locale)}"}
              </:meta>
              <:status><.app_status app={app} /></:status>
            </.link_row>
          </div>
        <% else %>
          <.empty_state title={tx("Noch keine Apps", "No apps yet")}>
            {tx(
              "Apps kommen aus App Store Connect oder werden als reine Android-App angelegt.",
              "Apps come from App Store Connect or are added as Android-only apps."
            )}
            <.link class="link" navigate="/apps#add-android-app">{tx("Android-App hinzufügen", "Add Android app")}</.link>
            <p :if={@connections != []} id="gp-map-discover-hint">
              {tx(
                "Oder lade alle Apps eines Service-Accounts mit „Apps von Google Play laden“ auf seiner Seite:",
                "Or load all apps of a service account with “Load apps from Google Play” on its page:"
              )}
              <span :for={{c, i} <- Enum.with_index(@connections)}>{if i > 0, do: ", "}<.link
                class="link"
                navigate={~p"/settings/google-play/connections/#{c.id}"}
              >{c.name}</.link></span>
            </p>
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
