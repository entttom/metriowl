defmodule ReviewRelayWeb.StoresLive.Account do
  @moduledoc """
  `/stores/apple/:id` and `/stores/google/:id` (admins): one store account with the same tabs for both stores:

    * `overview` – checklist of what works and what is missing, each with its fix
    * `access` – credentials (App Store Connect API key / Google Play service account), test, enable, delete
    * `apps` – the apps of the account; fetch them from the store (Apple: sync, Google: discovery + selection) and
      link Android-only apps with their iOS app
    * `sales` – sales data and statistics of this account (`ReviewRelayWeb.SalesLive.SourceSetup`)

  Replaces the former pages `/connections/:id`, `/settings/google-play/connections/:id` and the account-specific part
  of `/settings/sales`. Discovery and import of Google Play apps run in `start_async` tasks; a result is applied only
  while the page still shows the list it belongs to.
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.ReviewComponents
  import ReviewRelayWeb.ReviewsLive.Helpers
  import ReviewRelayWeb.StoresLive.Components

  alias ReviewRelay.Reviews.{AndroidApps, AppMerge, AppSettings, Connections, GooglePlay}
  alias ReviewRelayWeb.{Format, I18n, StepUpGuard}
  alias ReviewRelayWeb.SalesLive.SourceSetup
  alias ReviewRelayWeb.StoresLive.Data

  @tabs ~w(overview access apps sales)
  @sales_events SourceSetup.events()

  @impl true
  def mount(%{"store" => store, "id" => id}, _session, socket) when store in ["apple", "google"] do
    {:ok,
     socket
     |> assign(
       store: store,
       account_id: id,
       tab: "overview",
       welcome: false,
       discovery: nil,
       importing: nil,
       analytics_one_off: nil
     )
     |> StepUpGuard.assign_state()
     |> load()
     |> require_account()}
  end

  def mount(_params, _session, _socket), do: raise(ReviewRelayWeb.ReviewsLive.NotFoundError)

  defp require_account(%{assigns: %{account: nil}}), do: raise(ReviewRelayWeb.ReviewsLive.NotFoundError)
  defp require_account(socket), do: assign(socket, page_title: socket.assigns.account.name)

  defp load(socket) do
    data = Data.load(actor(socket))

    assign(socket,
      data: data,
      account: Data.account(data, socket.assigns.store, socket.assigns.account_id),
      all_apps: Enum.map(data.apps, & &1.app)
    )
  end

  # The account was removed meanwhile (other tab, other admin, delete): back to the overview.
  defp leave_if_gone(%{assigns: %{account: nil}} = socket), do: push_navigate(socket, to: "/stores")
  defp leave_if_gone(socket), do: socket

  @impl true
  def handle_params(params, _uri, socket) do
    tab = if params["tab"] in @tabs, do: params["tab"], else: "overview"

    socket =
      socket
      |> switch_account(params)
      |> assign(tab: tab, welcome: params["welcome"] == "1")
      |> maybe_discover(params)

    {:noreply, socket}
  end

  # A patch to another account of the same store: load it and drop the discovery state of the previous one.
  defp switch_account(%{assigns: %{store: store, account_id: id}} = socket, %{"store" => store, "id" => id}),
    do: socket

  defp switch_account(socket, %{"store" => store, "id" => id}) when store in ["apple", "google"] do
    socket
    |> assign(store: store, account_id: id, discovery: nil)
    |> load()
    |> require_account()
  end

  defp switch_account(socket, _params), do: socket

  # Right after connecting a Google Play account the apps tab loads the store's app list by itself.
  defp maybe_discover(%{assigns: %{store: "google", discovery: nil}} = socket, %{"discover" => "1", "tab" => "apps"}) do
    if connected?(socket), do: start_discovery(socket), else: socket
  end

  defp maybe_discover(socket, _params), do: socket

  # ------------------------------------------------------------------------------------------------ events

  @impl true
  def handle_event(event, params, socket) when event in @sales_events do
    {:noreply, socket} = SourceSetup.handle_event(event, params, socket)
    {:noreply, socket |> load() |> leave_if_gone()}
  end

  # App Store Connect ------------------------------------------------------------------------------

  # Security review finding 4: store credentials need a step-up.
  def handle_event("update", params, %{assigns: %{store: "apple"}} = socket) do
    StepUpGuard.run(socket, params, fn socket ->
      params = Map.put(params, "connectionId", socket.assigns.account.id)
      {:noreply, socket |> result(Connections.update(actor(socket), params)) |> load() |> leave_if_gone()}
    end)
  end

  def handle_event("test", _params, %{assigns: %{store: "apple"}} = socket) do
    {:noreply,
     socket |> result(Connections.test(actor(socket), socket.assigns.account.id)) |> load() |> leave_if_gone()}
  end

  def handle_event("sync", _params, %{assigns: %{store: "apple"}} = socket) do
    {:noreply,
     socket |> result(Connections.sync(actor(socket), socket.assigns.account.id)) |> load() |> leave_if_gone()}
  end

  def handle_event("delete", _params, %{assigns: %{store: "apple"}} = socket) do
    case Connections.delete(actor(socket), socket.assigns.account.id) do
      {:ok, _} = ok -> {:noreply, socket |> result(ok) |> push_navigate(to: ~p"/stores")}
      error -> {:noreply, socket |> result(error) |> load() |> leave_if_gone()}
    end
  end

  # Google Play ------------------------------------------------------------------------------------

  # Security review finding 4: the service-account key is a store credential.
  def handle_event("save_connection", params, %{assigns: %{store: "google"}} = socket) do
    StepUpGuard.run(socket, params, fn socket ->
      params = Map.put(params, "connectionId", socket.assigns.account.id)

      {:noreply,
       socket |> result(AppSettings.save_google_connection(actor(socket), params)) |> load() |> leave_if_gone()}
    end)
  end

  def handle_event("delete_connection", _params, %{assigns: %{store: "google"}} = socket) do
    case AppSettings.delete_google_connection(actor(socket), socket.assigns.account.id) do
      {:ok, _} = ok -> {:noreply, socket |> result(ok) |> push_navigate(to: ~p"/stores")}
      error -> {:noreply, socket |> result(error) |> load() |> leave_if_gone()}
    end
  end

  # One discovery or import at a time per page.
  def handle_event("discover_apps", _params, %{assigns: %{store: "google", importing: nil}} = socket),
    do: {:noreply, start_discovery(socket)}

  def handle_event("discover_apps", _params, socket), do: {:noreply, socket}

  # The import runs in a task: `AndroidApps.import_discovered/3` loads the list from Google again (up to 20 pages).
  # Only the package names come from the form; names and the "really listed" check come from that fresh list.
  def handle_event("import_discovered", _params, %{assigns: %{importing: %{}}} = socket), do: {:noreply, socket}

  def handle_event(
        "import_discovered",
        params,
        %{assigns: %{store: "google", account: %{id: id}, discovery: %{connection_id: id} = discovery}} = socket
      ) do
    selected = params |> Map.get("packages", []) |> List.wrap()
    actor = actor(socket)
    ref = make_ref()

    {:noreply,
     socket
     |> assign(importing: %{ref: ref, connection_id: id}, discovery: %{discovery | import_ref: ref})
     |> start_async(:import_discovered, fn -> AndroidApps.import_discovered(actor, id, selected) end)}
  end

  def handle_event("import_discovered", _params, socket), do: {:noreply, socket}

  # The suggestion buttons send `phx-value-*` (lower-case attribute names).
  def handle_event("merge_app", %{"source_id" => source_id, "target_id" => target_id}, socket) do
    {:noreply, socket |> result(AppMerge.merge(actor(socket), source_id, target_id)) |> load() |> leave_if_gone()}
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp start_discovery(socket) do
    connection_id = socket.assigns.account.id
    tenant_id = tenant_id(socket)

    socket
    |> assign(discovery: %{connection_id: connection_id, state: :loading, import_ref: nil})
    |> start_async(:discover_apps, fn -> {connection_id, GooglePlay.list_apps(tenant_id, connection_id)} end)
  end

  @impl true
  def handle_async(:discover_apps, {:ok, {connection_id, outcome}}, socket) do
    if match?(%{connection_id: ^connection_id}, socket.assigns.discovery) do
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

  def handle_async(:import_discovered, result, %{assigns: %{importing: %{ref: ref, connection_id: id}}} = socket) do
    current? = match?(%{connection_id: ^id, import_ref: ^ref}, socket.assigns.discovery)
    socket = socket |> assign(importing: nil) |> load()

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
      {:noreply, leave_if_gone(socket)}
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

  # ------------------------------------------------------------------------------------------------ render helpers

  defp t(locale, {de, en}), do: I18n.tr(locale, de, en)

  defp tab_items(account, locale) do
    problems = fn keys -> Enum.count(account.checks, &(&1.key in keys and &1.state in [:error, :todo])) end
    sales_keys = [:sales, :subscriptions, :finance, :analytics]

    [
      %{key: "overview", label: I18n.tr(locale, "Übersicht", "Overview")},
      %{key: "access", label: I18n.tr(locale, "Zugang", "Access"), count: nonzero(problems.([:access]))},
      %{key: "apps", label: "Apps", count: length(account.apps)},
      %{
        key: "sales",
        label: I18n.tr(locale, "Verkauf & Statistik", "Sales & statistics"),
        count: nonzero(problems.(sales_keys))
      }
    ]
    |> Enum.map(&Map.put(&1, :href, Data.href(account, if(&1.key == "overview", do: nil, else: &1.key))))
  end

  defp nonzero(0), do: nil
  defp nonzero(n), do: n

  defp description(%{store: :apple, connection: c, apps: apps}, locale),
    do: "App Store · #{key_type_label(c.key_type)} · Key ID #{c.key_id} · #{apps_label(length(apps), locale)}"

  defp description(%{store: :google, apps: apps}, locale),
    do: "Google Play · #{I18n.tr(locale, "Service-Account", "Service account")} · #{apps_label(length(apps), locale)}"

  defp key_type_label("individual"), do: "Individual API Key"
  defp key_type_label(_), do: "Team API Key"

  defp apps_label(1, locale), do: I18n.tr(locale, "1 App", "1 app")
  defp apps_label(count, locale), do: I18n.tr(locale, "#{count} Apps", "#{count} apps")

  defp app_state(account, app), do: Data.account_app_state(account, app)

  defp app_last_polled(%{store: :apple}, app), do: app.last_polled_at
  defp app_last_polled(%{store: :google}, app), do: app.google_last_polled_at

  defp app_tone(:ok), do: "good"
  defp app_tone(:error), do: "bad"
  defp app_tone(:pending), do: "info"
  defp app_tone(_), do: "neutral"

  defp app_status_text(:ok), do: {"Aktiv", "Active"}
  defp app_status_text(:pending), do: {"Erster Abruf läuft", "First fetch pending"}
  defp app_status_text(:error), do: {"Abruf fehlgeschlagen", "Fetching failed"}
  defp app_status_text(:off), do: {"Pausiert", "Paused"}
  defp app_status_text(:none), do: {"Nicht eingeschaltet", "Not switched on"}

  defp discovery_hint(:new), do: tx("Wird als Android-App angelegt.", "Will be added as an Android app.")

  defp discovery_hint({:map, app}),
    do:
      tx("Wird der vorhandenen App „%{name}“ zugeordnet.", "Will be mapped to the existing app “%{name}”.",
        name: app.name
      )

  defp discovery_hint({:taken, app}),
    do: tx("Bereits angelegt: „%{name}“.", "Already added: “%{name}”.", name: app.name)

  defp merge_confirm(source, target),
    do:
      tx(
        "„%{source}“ mit „%{target}“ zusammenführen? Reviews, Verkaufs- und Analysedaten der Android-App gehen auf „%{target}“ über, die Android-App wird entfernt. Das lässt sich nicht rückgängig machen.",
        "Merge “%{source}” into “%{target}”? Reviews, sales and analytics data of the Android app move to “%{target}”, the Android app is removed. This cannot be undone.",
        source: source.name,
        target: target.name
      )

  # ------------------------------------------------------------------------------------------------ render

  @impl true
  # The account is gone (deleted here or elsewhere); the page is navigating back to the overview.
  def render(%{account: nil} = assigns), do: ~H""

  def render(assigns) do
    assigns = assign(assigns, today: ReviewRelay.Sales.Filters.pacific_today())

    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={@account.name}
      description={description(@account, @locale)}
      back={%{href: ~p"/stores", label: tx("Store-Konten", "Store accounts")}}
    >
      <:actions>
        <.status_pill tone={elem(@account.summary, 0)}>{t(@locale, elem(@account.summary, 1))}</.status_pill>
      </:actions>

      <.tabs items={tab_items(@account, @locale)} current={@tab} label={tx("Bereiche des Kontos", "Account sections")} />

      <.overview_tab :if={@tab == "overview"} account={@account} welcome={@welcome} locale={@locale} />
      <.access_tab
        :if={@tab == "access"}
        account={@account}
        locale={@locale}
        current_actor={@current_actor}
        step_up_active={@step_up_active}
      />
      <.apps_tab
        :if={@tab == "apps"}
        account={@account}
        all_apps={@all_apps}
        discovery={@discovery}
        importing={@importing}
        welcome={@welcome}
        locale={@locale}
      />
      <.sales_tab
        :if={@tab == "sales"}
        account={@account}
        one_off={@analytics_one_off}
        detached={@data.detached}
        locale={@locale}
        today={@today}
        current_actor={@current_actor}
        step_up_active={@step_up_active}
      />
    </Layouts.settings>
    """
  end

  attr :account, :map, required: true
  attr :welcome, :boolean, default: false
  attr :locale, :string, required: true

  defp overview_tab(assigns) do
    ~H"""
    <div :if={@welcome} class="notice good stWelcome" role="status" id="store-welcome">
      <strong>{tx("Konto verbunden.", "Account connected.")}</strong>
      <p>
        {tx(
          "Unten siehst du, was schon funktioniert. Verkaufszahlen und Statistik sind optional – du kannst sie jetzt oder später einrichten.",
          "Below you see what already works. Sales and statistics are optional – set them up now or later."
        )}
      </p>
    </div>
    <.adm_section
      id="store-checklist"
      title={tx("Was funktioniert", "What works")}
      description={
        tx(
          "Jeder Punkt zeigt, was ReviewRelay mit diesem Konto kann und was dafür noch fehlt.",
          "Each item shows what ReviewRelay can do with this account and what is still missing."
        )
      }
    >
      <.checklist checks={@account.checks} locale={@locale} id="store-checks" />
    </.adm_section>
    """
  end

  attr :account, :map, required: true
  attr :locale, :string, required: true
  attr :current_actor, :any, required: true
  attr :step_up_active, :boolean, default: false

  defp access_tab(%{account: %{store: :apple}} = assigns) do
    ~H"""
    <form class="admForm admStack admConnForm" phx-submit="update" id={"connection-form-#{@account.id}"}>
      <.adm_section
        id="connection-edit"
        title={tx("App-Store-Connect-API-Schlüssel", "App Store Connect API key")}
        description={
          tx(
            "Der private Schlüssel wird verschlüsselt gespeichert und nie wieder angezeigt.",
            "The private key is stored encrypted and never shown again."
          )
        }
      >
        <:action>
          <button
            type="button"
            class="button secondary"
            phx-click="test"
            disabled={!@account.enabled}
            phx-disable-with={tx("Wird getestet …", "Testing …")}
            id="store-test"
          >{tx("Erneut testen", "Test again")}</button>
        </:action>
        <div :if={@account.last_error} class="notice warn" role="status">
          <p>
            {tx(
              "Der letzte Test ist fehlgeschlagen. Prüfe Key ID, Issuer ID und Schlüssel – oder teste erneut, falls Apple nur kurz nicht erreichbar war.",
              "The last test failed. Check the Key ID, Issuer ID and key – or test again if Apple was only briefly unreachable."
            )}
          </p>
          <details class="admTech" id={"connection-#{@account.id}-error"} phx-mounted={JS.ignore_attributes("open")}>
            <summary>{tx("Technische Details", "Technical details")}</summary><pre>{@account.last_error}</pre>
          </details>
        </div>
        <.apple_fields connection={@account.connection} locale={@locale} />
        <.check_field
          name="enabled"
          label={tx("Konto aktiv", "Account active")}
          description={
            tx(
              "Ausgeschaltet werden keine neuen Reviews abgefragt und keine Antworten veröffentlicht. Vorhandene Reviews und Daten bleiben erhalten.",
              "Switched off, no new reviews are fetched and no replies are published. Existing reviews and data are kept."
            )
          }
          checked={@account.enabled}
        />
        <ReviewRelayWeb.SecurityComponents.step_up_fields actor={@current_actor} locale={@locale} active={@step_up_active} />
        <:footer>
          <span class="admFootNote">{tx(
            "Geänderte Zugangsdaten werden beim Speichern getestet.",
            "Changed credentials are tested when saving."
          )}</span>
          <button class="button" type="submit">{tx("Speichern", "Save")}</button>
        </:footer>
      </.adm_section>
    </form>
    <.delete_section account={@account} />
    """
  end

  defp access_tab(assigns) do
    ~H"""
    <form class="admForm admStack" phx-submit="save_connection" id={"gp-form-#{@account.id}"}>
      <.adm_section
        id="gp-connection-general"
        title={tx("Google-Play-Service-Account", "Google Play service account")}
        description={
          tx(
            "Die Zugangsdaten werden verschlüsselt gespeichert und nie wieder angezeigt.",
            "The credentials are stored encrypted and never shown again."
          )
        }
      >
        <div :if={@account.last_error} class="notice warn" role="status">
          <p>
            {tx(
              "Google hat den Zugang zuletzt abgelehnt. Prüfe, ob der Service-Account in der Play Console eingeladen ist und die nötigen Berechtigungen hat.",
              "Google last refused access. Check that the service account is invited in the Play Console and has the required permissions."
            )}
          </p>
          <details class="admTech" id={"gp-connection-#{@account.id}-error"} phx-mounted={JS.ignore_attributes("open")}>
            <summary>{tx("Technische Details", "Technical details")}</summary><pre>{@account.last_error}</pre>
          </details>
        </div>
        <.google_fields connection={@account.connection} />
        <.check_field
          name="enabled"
          label={tx("Konto aktiv", "Account active")}
          description={
            tx(
              "Ausgeschaltet werden keine neuen Reviews abgefragt und keine Antworten veröffentlicht. Vorhandene Reviews und Daten bleiben erhalten.",
              "Switched off, no new reviews are fetched and no replies are published. Existing reviews and data are kept."
            )
          }
          checked={@account.enabled}
        />
        <ReviewRelayWeb.SecurityComponents.step_up_fields actor={@current_actor} locale={@locale} active={@step_up_active} />
        <:footer>
          <button class="button" type="submit">{tx("Speichern", "Save")}</button>
        </:footer>
      </.adm_section>
    </form>
    <.delete_section account={@account} />
    """
  end

  attr :account, :map, required: true

  defp delete_section(assigns) do
    assigns = assign(assigns, count: length(assigns.account.apps))

    ~H"""
    <.adm_section id="connection-delete" tone="danger" title={tx("Konto entfernen", "Remove account")}>
      <div class="admDangerRow">
        <div>
          <p class="fieldHint">
            <%= if @count > 0 do %>
              {tx(
                "Noch mit diesen Apps verknüpft: %{apps}. Solange Apps das Konto nutzen, kann es nicht entfernt werden – deaktiviere es stattdessen; Apps, Reviews und Antworten bleiben erhalten.",
                "Still linked with these apps: %{apps}. While apps use the account it cannot be removed – disable it instead; apps, reviews and replies are kept.",
                apps: Enum.map_join(@account.apps, ", ", & &1.name)
              )}
            <% else %>
              {tx(
                "Entfernt das Konto und die gespeicherten Zugangsdaten endgültig.",
                "Permanently removes the account and its stored credentials."
              )}
            <% end %>
          </p>
        </div>
        <button
          :if={@count == 0}
          type="button"
          class="button danger"
          phx-click={if @account.store == :apple, do: "delete", else: "delete_connection"}
          data-confirm={
            tx("Konto „%{name}“ endgültig entfernen?", "Permanently remove the account “%{name}”?", name: @account.name)
          }
        >{tx("Entfernen", "Remove")}</button>
      </div>
    </.adm_section>
    """
  end

  attr :account, :map, required: true
  attr :all_apps, :list, required: true
  attr :discovery, :map, default: nil
  attr :importing, :map, default: nil
  attr :welcome, :boolean, default: false
  attr :locale, :string, required: true

  defp apps_tab(assigns) do
    own_ids = MapSet.new(assigns.account.apps, & &1.id)

    assigns =
      assign(assigns,
        pairs:
          if(assigns.account.store == :google,
            do: assigns.all_apps |> AppMerge.suggestions() |> Enum.filter(fn {source, _} -> source.id in own_ids end),
            else: []
          )
      )

    ~H"""
    <.adm_section
      id="connection-apps"
      flush
      title={tx("Apps dieses Kontos", "Apps of this account")}
      description={
        if @account.store == :apple,
          do:
            tx(
              "ReviewRelay übernimmt alle Apps des App-Store-Connect-Kontos. Neue App in App Store Connect? Einfach erneut abrufen.",
              "ReviewRelay takes over every app of the App Store Connect account. New app in App Store Connect? Just fetch again."
            ),
          else:
            tx(
              "Apps, deren Google-Play-Reviews über dieses Konto abgefragt werden. Einstellungen pro App findest du auf der Seite der App.",
              "Apps whose Google Play reviews are fetched through this account. Per-app settings are on the app's page."
            )
      }
    >
      <:action>
        <button
          :if={@account.store == :apple}
          class="button secondary"
          type="button"
          disabled={!@account.enabled}
          phx-click="sync"
          phx-disable-with={tx("Apps werden abgerufen …", "Fetching apps …")}
          id="store-sync"
        >{tx("Apps abrufen", "Fetch apps")}</button>
      </:action>
      <%= if @account.apps != [] do %>
        <div class="admList">
          <.link_row :for={app <- @account.apps} id={"store-account-app-#{app.id}"} navigate={"/apps/#{app.id}#stores"}>
            <:title>{app.name}</:title>
            <:meta>
              <span class="admMono">
                {if @account.store == :apple, do: app.bundle_id || app.apple_id, else: app.google_package_name}
              </span>
              <%= if app_last_polled(@account, app) do %>
                · {tx("Zuletzt abgefragt", "Last fetched")} {Format.date_time(app_last_polled(@account, app), @locale)}
              <% end %>
            </:meta>
            <:status>
              <.status_pill tone={app_tone(app_state(@account, app))}>
                {t(@locale, app_status_text(app_state(@account, app)))}
              </.status_pill>
            </:status>
          </.link_row>
        </div>
      <% else %>
        <.empty_state
          compact
          title={tx("Noch keine Apps", "No apps yet")}
          text={
            if @account.store == :apple,
              do: tx("Rufe die Apps des Kontos mit „Apps abrufen“ ab.", "Fetch the account's apps with “Fetch apps”."),
              else:
                tx(
                  "Lade die Apps unten von Google Play oder lege eine App manuell per Package-Name an.",
                  "Load the apps from Google Play below or add an app manually by package name."
                )
          }
        />
      <% end %>
    </.adm_section>

    <.merge_suggestions :if={@pairs != []} pairs={@pairs} />

    <.discovery_section
      :if={@account.store == :google}
      account={@account}
      discovery={@discovery}
      importing={@importing}
      locale={@locale}
    />
    """
  end

  attr :pairs, :list, required: true

  defp merge_suggestions(assigns) do
    ~H"""
    <.adm_section
      id="merge-suggestions"
      flush
      title={tx("Gleiche App in beiden Stores?", "Same app in both stores?")}
      description={
        tx(
          "Diese Android-Apps gehören vermutlich zu einer vorhandenen iOS-App. Zusammengeführt zeigt eine App die Reviews und Daten aus App Store und Google Play.",
          "These Android apps probably belong to an existing iOS app. Merged, one app shows the reviews and data from the App Store and Google Play."
        )
      }
    >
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
            <.link class="button secondary" navigate={"/apps/#{source.id}#stores"}>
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

  attr :account, :map, required: true
  attr :discovery, :map, default: nil
  attr :importing, :map, default: nil
  attr :locale, :string, required: true

  defp discovery_section(assigns) do
    assigns =
      assign(assigns,
        state: assigns.discovery && assigns.discovery.connection_id == assigns.account.id && assigns.discovery.state,
        importing_here: assigns.importing != nil
      )

    ~H"""
    <.adm_section
      id="gp-connection-discover"
      title={tx("Apps von Google Play laden", "Load apps from Google Play")}
      description={
        tx(
          "Zeigt alle Apps, auf die dieser Service-Account in der Play Console Zugriff hat. Du wählst aus, welche ReviewRelay übernimmt.",
          "Shows every app this service account can access in the Play Console. You choose which ones ReviewRelay takes over."
        )
      }
    >
      <:action>
        <button
          id="gp-discover-button"
          type="button"
          class="button secondary"
          phx-click="discover_apps"
          disabled={!@account.enabled or @state == :loading or @importing_here}
        >
          {if @state == :loading,
            do: tx("Apps werden geladen …", "Loading apps …"),
            else: tx("Apps von Google Play laden", "Load apps from Google Play")}
        </button>
      </:action>
      <p :if={!@account.enabled} class="fieldHint">
        {tx("Das Konto ist deaktiviert. Aktiviere es unter „Zugang“.", "The account is disabled. Enable it under “Access”.")}
      </p>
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
            <fieldset class="admFieldset" id="gp-discover-apps" disabled={@importing_here}>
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
            <div class="admRowActions">
              <button
                id="gp-discover-submit"
                class="button"
                type="submit"
                disabled={@importing_here or Enum.all?(planned, &match?({:taken, _}, &1.status))}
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
              "Dafür muss im Google-Cloud-Projekt des Service-Accounts die „Google Play Developer Reporting API“ aktiviert sein. Ohne sie legst du Apps manuell per Package-Name an.",
              "This needs the “Google Play Developer Reporting API” enabled in the Google Cloud project of the service account. Without it, add apps manually by package name."
            )}
            <.link class="link" navigate="/apps#add-android-app">{tx("Android-App hinzufügen", "Add Android app")}</.link>
          </p>
      <% end %>
    </.adm_section>
    """
  end

  attr :account, :map, required: true
  attr :locale, :string, required: true
  attr :today, :any, required: true
  attr :current_actor, :any, required: true
  attr :step_up_active, :boolean, default: false
  attr :one_off, :map, default: nil
  attr :detached, :list, default: []

  defp sales_tab(assigns) do
    store = if assigns.account.store == :google, do: "google_play", else: "apple"
    assigns = assign(assigns, store: store, detached: Enum.filter(assigns.detached, &(&1.store == store and !&1.demo)))

    ~H"""
    <%= cond do %>
      <% @account.source -> %>
        <.adm_section
          id="sales-source"
          title={tx("Verkaufszahlen & Statistik", "Sales & statistics")}
          description={
            tx(
              "ReviewRelay liest die Berichte nur; im Store wird nichts verändert.",
              "ReviewRelay only reads the reports; nothing is changed in the store."
            )
          }
        >
          <SourceSetup.source_panel
            source={@account.source}
            status={@account.status}
            locale={@locale}
            today={@today}
            step_up_active={@step_up_active}
            current_actor={@current_actor}
            one_off={@one_off}
          />
        </.adm_section>
      <% !@account.enabled -> %>
        <.adm_section id="sales-source" title={tx("Verkaufszahlen & Statistik", "Sales & statistics")}>
          <div class="notice warn" role="status">
            <p>
              {tx(
                "Das Konto ist deaktiviert. Aktiviere es, um Verkaufszahlen einzurichten.",
                "The account is disabled. Enable it to set up sales data."
              )}
            </p>
            <.link class="button secondary sm" patch={Data.href(@account, "access")}>{tx("Zum Zugang", "Go to access")}</.link>
          </div>
        </.adm_section>
      <% true -> %>
        <.adm_section
          id="sales-source"
          title={tx("Verkaufszahlen & Statistik einrichten", "Set up sales & statistics")}
          description={
            if @account.store == :apple,
              do:
                tx(
                  "Optional. Für Downloads, Umsatz, Abos und Seitenaufrufe deiner Apps. Du brauchst nur noch die Vendor-Nummer – der API-Schlüssel ist schon gespeichert.",
                  "Optional. For downloads, revenue, subscriptions and page views of your apps. You only need the vendor number – the API key is already stored."
                ),
              else:
                tx(
                  "Optional. Für Käufe, Auszahlungen und Installationen deiner Apps. Google bietet dafür keine Schnittstelle, sondern legt Berichte in einem Cloud-Storage-Bucket ab, den ReviewRelay liest.",
                  "Optional. For purchases, payouts and installs of your apps. Google offers no API for this but writes reports into a Cloud Storage bucket that ReviewRelay reads."
                )
          }
        >
          <div :if={@account.store == :apple} class="notice info stRoleNote" role="note" id="sales-roles">
            <strong>{tx("Welche Rolle braucht der API-Schlüssel?", "Which role does the API key need?")}</strong>
            <ul>
              <li>{tx("Reviews: „Customer Support“ reicht.", "Reviews: “Customer Support” is enough.")}</li>
              <li>
                {tx(
                  "Downloads, Umsatz, Abos, Seitenaufrufe: „Sales“ (oder Finance, Admin).",
                  "Downloads, revenue, subscriptions, page views: “Sales” (or Finance, Admin)."
                )}
              </li>
              <li>{tx("Auszahlungen: „Finance“ (oder Admin).", "Payouts: “Finance” (or Admin).")}</li>
            </ul>
            <p>
              {tx(
                "Die Rolle änderst du in App Store Connect unter „Benutzer und Zugriff“ › „Integrationen“. Nach dem Verbinden prüft ReviewRelay, welche Berichte lesbar sind.",
                "Change the role in App Store Connect under “Users and Access” › “Integrations”. After connecting, ReviewRelay checks which reports are readable."
              )}
            </p>
          </div>
          <div :if={@detached != []} class="notice info" role="note" id="sales-detached-hint">
            <p>
              {tx(
                "Es gibt getrennte Verkaufsdaten dieses Stores. Gehören sie zu diesem Konto, verbinde sie wieder, statt neu zu verbinden – so bleibt die Historie erhalten:",
                "There is detached sales data of this store. If it belongs to this account, attach it again instead of connecting anew – the history is kept:"
              )}
              <.link :for={source <- @detached} navigate={"/stores/sources/#{source.id}"} class="link">{source.name}</.link>
            </p>
          </div>
          <SourceSetup.connect_form store={@store} connection={@account.connection} today={@today} />
        </.adm_section>
    <% end %>
    """
  end
end
