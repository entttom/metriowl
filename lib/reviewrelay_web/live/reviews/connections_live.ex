defmodule ReviewRelayWeb.ConnectionsLive.Index do
  @moduledoc """
  App Store Connect connections `/connections` (`src/app/connections/page.tsx`): .p8 upload (≤ 64 KB) or pasted key,
  test on save, sync apps, enable/disable, delete only when unused.
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.ReviewComponents
  import ReviewRelayWeb.ReviewsLive.Helpers

  alias ReviewRelay.Reviews.Connections

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(connection_id: nil)
     |> ReviewRelayWeb.StepUpGuard.assign_state()
     |> load()}
  end

  @impl true
  def handle_params(%{"id" => id}, _uri, socket) do
    socket = socket |> assign(connection_id: id) |> assign_connection()

    case socket.assigns.connection do
      nil -> raise ReviewRelayWeb.ReviewsLive.NotFoundError
      connection -> {:noreply, assign(socket, page_title: connection.name)}
    end
  end

  def handle_params(_params, _uri, socket),
    do: {:noreply, socket |> assign(connection_id: nil, page_title: "App Store Connect") |> assign_connection()}

  # The connection of the subpage, picked from the (tenant-scoped) list.
  # The entry of this subpage was removed meanwhile (other tab, other admin): back to the list instead of showing
  # the list under the entry's address.
  defp leave_if_gone(%{assigns: %{connection_id: id, connection: nil}} = socket) when is_binary(id),
    do: push_navigate(socket, to: "/connections")

  defp leave_if_gone(socket), do: socket

  defp assign_connection(%{assigns: %{connection_id: id, connections: connections}} = socket),
    do: assign(socket, connection: id && Enum.find(connections, &(&1.id == id)))

  defp load(socket) do
    actor = actor(socket)

    assign(socket,
      connections: actor |> Connections.list() |> Enum.sort_by(& &1.created_at, {:desc, DateTime}),
      apps_by_connection: Connections.apps_by_connection(actor)
    )
  end

  # The .p8 file is read in the browser (P8File hook, ≤ 64 KB, .p8 only) into the privateKey field; the server
  # validates the PEM markers exactly like a pasted key.
  @impl true
  # Security review finding 4: store credentials need a step-up.
  def handle_event("create", params, socket) do
    ReviewRelayWeb.StepUpGuard.run(socket, params, fn socket ->
      {:noreply, socket |> result(Connections.create(actor(socket), params)) |> load()}
    end)
  end

  def handle_event("update", params, socket) do
    ReviewRelayWeb.StepUpGuard.run(socket, params, fn socket ->
      {:noreply,
       socket |> result(Connections.update(actor(socket), params)) |> load() |> assign_connection() |> leave_if_gone()}
    end)
  end

  def handle_event("sync", %{"connection_id" => id}, socket) do
    {:noreply,
     socket |> result(Connections.sync(actor(socket), id)) |> load() |> assign_connection() |> leave_if_gone()}
  end

  # After a delete the subpage is gone: back to the list with the flash.
  def handle_event("delete", %{"connection_id" => id}, socket) do
    case Connections.delete(actor(socket), id) do
      {:ok, _} = ok -> {:noreply, socket |> result(ok) |> push_navigate(to: ~p"/connections")}
      error -> {:noreply, socket |> result(error) |> load() |> assign_connection() |> leave_if_gone()}
    end
  end

  defp apps_count(apps_by_connection, connection), do: length(Map.get(apps_by_connection, connection.id, []))

  defp key_type_label("individual"), do: "Individual API Key"
  defp key_type_label(_), do: "Team API Key"

  attr :connection, :map, required: true
  attr :locale, :string, required: true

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

  @impl true
  def render(%{connection: %{}} = assigns) do
    assigns = assign(assigns, apps: apps_count(assigns.apps_by_connection, assigns.connection))

    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={@connection.name}
      description={"#{key_type_label(@connection.key_type)} · Key ID #{@connection.key_id} · #{apps_label(@apps, @locale)}"}
      back={%{href: ~p"/connections", label: "App Store Connect"}}
    >
      <:actions><.connection_status connection={@connection} locale={@locale} /></:actions>

      <.adm_section
        id="connection-apps"
        title="Apps"
        description={
          tx(
            "Nach dem Speichern „Apps synchronisieren“ ausführen, um die Apps des Accounts zu übernehmen.",
            "After saving, run “Sync apps” to import the account’s apps."
          )
        }
      >
        <:status>
          <.status_pill tone="info">{apps_label(@apps, @locale)}</.status_pill>
        </:status>
        <details
          :if={@connection.last_error}
          id={"connection-#{@connection.id}-error"}
          class="admTech"
          phx-mounted={JS.ignore_attributes("open")}
        >
          <summary>{tx("Letzten Fehler anzeigen", "Show last error")}</summary><pre>{@connection.last_error}</pre>
        </details>
        <div class="admRowActions">
          <button
            class="button secondary"
            type="button"
            disabled={!@connection.enabled}
            phx-click="sync"
            phx-value-connection_id={@connection.id}
          >{tx("Apps synchronisieren", "Sync apps")}</button>
        </div>
      </.adm_section>

      <form class="admForm admStack admConnForm" phx-submit="update" id={"connection-form-#{@connection.id}"}>
        <input type="hidden" name="connectionId" value={@connection.id} />
        <.adm_section id="connection-edit" title={tx("Verbindung bearbeiten", "Edit connection")}>
          <div class="admGrid2">
            <.field label={tx("Name", "Name")} error={tx("Bitte einen Namen eingeben.", "Please enter a name.")}>
              <input name="name" required maxlength="100" value={@connection.name} autocomplete="off" />
            </.field>
            <.field label={tx("Key-Typ", "Key type")}>
              <select name="keyType"><option value="team" selected={@connection.key_type == "team"}>
                Team API Key
              </option><option value="individual" selected={@connection.key_type == "individual"}>
                Individual API Key
              </option></select>
            </.field>
            <.field label="Key ID" error={tx("Bitte die Key ID eingeben.", "Please enter the Key ID.")}>
              <input
                name="keyId"
                required
                value={@connection.key_id}
                autocomplete="off"
                spellcheck="false"
                class="admMono"
              />
            </.field>
            <.field
              class="admIssuerField"
              label="Issuer ID"
              hint={tx("Nur für Team Keys erforderlich.", "Required for Team Keys only.")}
            >
              <input
                name="issuerId"
                value={@connection.issuer_id}
                autocomplete="off"
                spellcheck="false"
                class="admMono"
              />
            </.field>
          </div>
          <.secret_field
            locale={@locale}
            label={tx("Privater Schlüssel (.p8)", "Private key (.p8)")}
            name="privateKey"
            configured
            multiline
            placeholder="-----BEGIN PRIVATE KEY-----"
            hint={
              tx(
                "Zum Ersetzen den neuen Schlüssel einfügen oder unten eine .p8-Datei hochladen.",
                "To replace it, paste the new key or upload a .p8 file below."
              )
            }
          />
          <.field
            label={tx("Neue .p8-Datei hochladen", "Upload new .p8 file")}
            optional={tx("optional", "optional")}
          >
            <input
              type="file"
              accept=".p8,application/pkcs8,text/plain"
              id={"p8-#{@connection.id}"}
              phx-hook="P8File"
              data-locale={@locale}
            />
          </.field>
          <.check_field
            name="enabled"
            label={tx("Aktiv", "Active")}
            description={
              tx(
                "Deaktivierte Verbindungen werden nicht abgefragt; Antworten können nicht veröffentlicht werden.",
                "Disabled connections are not polled; responses cannot be published."
              )
            }
            checked={@connection.enabled}
          />
          <ReviewRelayWeb.SecurityComponents.step_up_fields
            actor={@current_actor}
            locale={@locale}
            active={@step_up_active}
          />
        </.adm_section>

        <div class="admSaveBar">
          <span class="admFootNote">{tx(
            "Geänderte Zugangsdaten werden beim Speichern getestet.",
            "Changed credentials are tested when saving."
          )}</span>
          <button class="button" type="submit">{tx("Speichern", "Save")}</button>
        </div>
      </form>

      <.adm_section id="connection-delete" tone="danger" title={tx("Verbindung löschen", "Delete connection")}>
        <div class="admDangerRow">
          <div>
            <p class="fieldHint">
              {if @apps > 0,
                do:
                  tx(
                    "Wird noch von %{apps} verwendet und kann deshalb nicht gelöscht werden. Deaktiviere die Verbindung stattdessen – Apps, Reviews und Antworten bleiben erhalten.",
                    "Still used by %{apps}, so it cannot be deleted. Disable the connection instead – apps, reviews and responses are kept.",
                    apps: apps_label(@apps, @locale)
                  ),
                else:
                  tx(
                    "Entfernt die Verbindung und den gespeicherten Schlüssel endgültig.",
                    "Permanently removes the connection and its stored key."
                  )}
            </p>
          </div>
          <button
            :if={@apps == 0}
            type="button"
            class="button danger"
            phx-click="delete"
            phx-value-connection_id={@connection.id}
            data-confirm={
              tx(
                "App-Store-Verbindung „%{name}“ endgültig löschen?",
                "Permanently delete the App Store connection “%{name}”?",
                name: @connection.name
              )
            }
          >{tx("Löschen", "Delete")}</button>
        </div>
      </.adm_section>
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
      title="App Store Connect"
      description={
        tx(
          "Verbinde App-Store-Connect-Accounts über einen API-Schlüssel. ReviewRelay liest damit Reviews und veröffentlicht Antworten.",
          "Connect App Store Connect accounts with an API key. ReviewRelay uses it to read reviews and publish responses."
        )
      }
    >
      <.adm_section
        flush
        title={tx("Verbindungen", "Connections")}
        description={
          tx(
            "Nach dem Speichern „Apps synchronisieren“ ausführen, um die Apps des Accounts zu übernehmen.",
            "After saving, run “Sync apps” to import the account’s apps."
          )
        }
      >
        <%= if @connections != [] do %>
          <div class="admList">
            <.link_row
              :for={connection <- @connections}
              id={"connection-#{connection.id}"}
              navigate={~p"/connections/#{connection.id}"}
            >
              <:title>{connection.name}</:title>
              <:meta>
                {key_type_label(connection.key_type)} · Key ID <span class="admMono">{connection.key_id}</span>
                · {apps_label(apps_count(@apps_by_connection, connection), @locale)}
              </:meta>
              <:status><.connection_status connection={connection} locale={@locale} /></:status>
            </.link_row>
          </div>
        <% else %>
          <.empty_state title={tx("Noch keine Verbindung", "No connection yet")}>
            {tx(
              "Füge unten deinen ersten App-Store-Connect-API-Schlüssel hinzu.",
              "Add your first App Store Connect API key below."
            )}
          </.empty_state>
        <% end %>
      </.adm_section>

      <form class="admConnForm" phx-submit="create" id="connection-create-form">
        <.adm_section
          title={tx("Verbindung hinzufügen", "Add connection")}
          description={
            tx(
              "Der private Schlüssel wird verschlüsselt gespeichert und nie wieder angezeigt.",
              "The private key is stored encrypted and never shown again."
            )
          }
        >
          <ReviewRelayWeb.SetupGuide.app_store
            id="connections-guide"
            submit={tx("Speichern und testen", "Save and test")}
          />
          <div class="admGrid2">
            <.field
              label={tx("Name", "Name")}
              hint={tx("Nur zur Unterscheidung in ReviewRelay.", "Only used to tell connections apart.")}
              error={tx("Bitte einen Namen eingeben.", "Please enter a name.")}
            >
              <input
                name="name"
                required
                maxlength="100"
                placeholder={tx("z. B. Meine Firma", "e.g. My company")}
                autocomplete="off"
              />
            </.field>
            <.field label={tx("Key-Typ", "Key type")}>
              <select name="keyType"><option value="team" selected>Team API Key</option><option value="individual">
                Individual API Key
              </option></select>
            </.field>
            <.field label="Key ID" error={tx("Bitte die Key ID eingeben.", "Please enter the Key ID.")}>
              <input name="keyId" required placeholder="2X9R4HXF34" autocomplete="off" spellcheck="false" class="admMono" />
            </.field>
            <.field
              class="admIssuerField"
              label="Issuer ID"
              hint={tx("Nur für Team Keys erforderlich.", "Required for Team Keys only.")}
            >
              <input name="issuerId" placeholder="a1b2c3d4-…" autocomplete="off" spellcheck="false" class="admMono" />
            </.field>
          </div>
          <fieldset class="admFieldset">
            <legend>{tx("Privater Schlüssel (.p8)", "Private key (.p8)")}</legend>
            <.field label={tx(".p8-Datei hochladen", "Upload .p8 file")}>
              <input
                type="file"
                accept=".p8,application/pkcs8,text/plain"
                id="p8-create"
                phx-hook="P8File"
                data-locale={@locale}
              />
            </.field>
            <.field
              label={tx("… oder Inhalt einfügen", "… or paste the contents")}
              optional={tx("alternativ", "alternative")}
            >
              <textarea
                name="privateKey"
                placeholder="-----BEGIN PRIVATE KEY-----"
                autocomplete="off"
                spellcheck="false"
                class="admMono"
              ></textarea>
            </.field>
          </fieldset>
          <ReviewRelayWeb.SecurityComponents.step_up_fields
            actor={@current_actor}
            locale={@locale}
            active={@step_up_active}
          />
          <:footer>
            <span class="admFootNote">{tx(
              "Die Verbindung wird beim Speichern getestet.",
              "The connection is tested when saving."
            )}</span>
            <button class="button" type="submit">{tx("Speichern und testen", "Save and test")}</button>
          </:footer>
        </.adm_section>
      </form>
    </Layouts.settings>
    """
  end

  defp apps_label(1, locale), do: ReviewRelayWeb.I18n.tr(locale, "1 App", "1 app")
  defp apps_label(count, locale), do: ReviewRelayWeb.I18n.tr(locale, "#{count} Apps", "#{count} apps")
end
