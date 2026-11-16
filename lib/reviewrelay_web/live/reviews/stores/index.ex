defmodule ReviewRelayWeb.StoresLive.Index do
  @moduledoc """
  `/stores` (admins): every store account (App Store Connect and Google Play) as a card with its checklist summary,
  and every app with one cell per store feature (App Store reviews, Google Play reviews, sales, statistics).

  Built for one developer with an account per store as well as for agencies with many accounts: search (app, bundle
  id, package name, account), store filter, “only problems” and grouping of the apps by account live in the URL
  (`?q=&store=&show=problems&group=account`), so a filtered view can be bookmarked and shared.
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.ReviewComponents
  import ReviewRelayWeb.StoresLive.Components

  alias ReviewRelay.Reviews.AppMerge
  alias ReviewRelayWeb.I18n
  alias ReviewRelayWeb.StoresLive.Data

  @filter_keys ~w(q store show group)

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: tx("Store-Konten", "Store accounts"),
       data: Data.load(socket.assigns.current_actor),
       filters: %{}
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    filters =
      params
      |> Map.take(@filter_keys)
      |> Map.reject(fn {_k, v} -> v in [nil, ""] end)

    {:noreply, assign(socket, filters: filters)}
  end

  @impl true
  def handle_event("filter", params, socket) do
    query = params |> Map.take(@filter_keys) |> Map.reject(fn {_k, v} -> v in [nil, "", "all"] end)
    path = if query == %{}, do: "/stores", else: "/stores?" <> URI.encode_query(query)
    {:noreply, push_patch(socket, to: path, replace: true)}
  end

  def handle_event("merge_duplicates", _params, socket) do
    actor = socket.assigns.current_actor
    locale = socket.assigns.locale

    socket =
      case AppMerge.merge_duplicates(actor, Data.sales_connection_ids(socket.assigns.data)) do
        {:ok, message} -> put_flash(socket, :info, t(locale, message))
        {:error, message, _detail} -> put_flash(socket, :error, t(locale, message))
      end

    {:noreply, assign(socket, data: Data.load(actor))}
  end

  defp t(locale, {de, en}), do: I18n.tr(locale, de, en)

  attr :row, :map, required: true
  attr :key, :atom, required: true
  attr :locale, :string, required: true

  defp cell(assigns) do
    assigns = assign(assigns, cell: assigns.row.cells[assigns.key])

    ~H"""
    <td class={"stCell stCell-#{@cell.state}"} data-cell={@key} data-state={@cell.state}>
      <%= if @cell.href do %>
        <.link navigate={@cell.href} class="stCellLink" title={t(@locale, @cell.text)}>
          <.state_mark state={@cell.state} locale={@locale} /><span class="stCellText">{t(@locale, @cell.text)}</span>
        </.link>
      <% else %>
        <span class="stCellLink" title={t(@locale, @cell.text)}>
          <.state_mark state={@cell.state} locale={@locale} /><span class="stCellText">{t(@locale, @cell.text)}</span>
        </span>
      <% end %>
    </td>
    """
  end

  defp app_identifier(app), do: app.bundle_id || app.google_package_name || app.apple_id

  attr :row, :map, required: true
  attr :locale, :string, required: true

  defp app_row(assigns) do
    ~H"""
    <tr id={"store-app-#{@row.app.id}"} data-problems={@row.problems}>
      <th scope="row" class="stAppCell">
        <.link navigate={"/apps/#{@row.app.id}#stores"} class="stAppName" title={@row.app.name}>{@row.app.name}</.link>
        <span class="stAppMeta admMono" title={app_identifier(@row.app)}>{app_identifier(@row.app)}</span>
      </th>
      <.cell row={@row} key={:app_store} locale={@locale} />
      <.cell row={@row} key={:google_play} locale={@locale} />
      <.cell row={@row} key={:sales} locale={@locale} />
      <.cell row={@row} key={:statistics} locale={@locale} />
    </tr>
    """
  end

  @impl true
  def render(assigns) do
    shown = Data.filter(assigns.data, assigns.filters)

    assigns =
      assign(assigns,
        shown: shown,
        filtered?: Map.drop(assigns.filters, ["group"]) != %{},
        grouped?: assigns.filters["group"] == "account",
        problems: Enum.sum(Enum.map(assigns.data.accounts, &Data.problem_count/1))
      )

    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={tx("Store-Konten", "Store accounts")}
      wide
      description={
        tx(
          "Deine Konten bei App Store und Google Play und was mit ihnen schon funktioniert: Reviews, Verkaufszahlen und Statistik.",
          "Your App Store and Google Play accounts and what already works with them: reviews, sales and statistics."
        )
      }
    >
      <:actions>
        <.link class="button" navigate="/stores/new" id="stores-connect">{tx("Konto verbinden", "Connect account")}</.link>
      </:actions>

      <%= if @data.accounts == [] do %>
        <.adm_section id="stores-empty" title={tx("Noch kein Store-Konto", "No store account yet")}>
          <.empty_state
            icon="store"
            title={tx("Verbinde dein erstes Konto", "Connect your first account")}
            text={
              tx(
                "Mit einem App-Store-Connect- oder Google-Play-Konto holt ReviewRelay die Reviews deiner Apps, veröffentlicht Antworten und – wenn du willst – Verkaufszahlen und Statistik.",
                "With an App Store Connect or Google Play account ReviewRelay fetches the reviews of your apps, publishes replies and – if you like – sales and statistics."
              )
            }
          >
            <:action>
              <.link class="button" navigate="/stores/new">{tx("Konto verbinden", "Connect account")}</.link>
            </:action>
          </.empty_state>
        </.adm_section>
      <% else %>
        <form class="filterBar stFilters" id="stores-filter" phx-change="filter" phx-submit="filter" role="search">
          <label class="stSearch">
            <span class="srOnly">{tx("Suchen", "Search")}</span>
            <input
              type="search"
              name="q"
              value={@filters["q"]}
              placeholder={
                tx("App, Bundle-ID, Package-Name oder Konto suchen", "Search app, bundle ID, package name or account")
              }
              phx-debounce="250"
              autocomplete="off"
            />
          </label>
          <div class="toolbarGroup">
            <label>
              <span class="srOnly">{tx("Store", "Store")}</span>
              <select name="store">
                <option value="all">{tx("Alle Stores", "All stores")}</option>
                <option value="apple" selected={@filters["store"] == "apple"}>App Store</option>
                <option value="google" selected={@filters["store"] == "google"}>Google Play</option>
              </select>
            </label>
            <label>
              <span class="srOnly">{tx("Anzeigen", "Show")}</span>
              <select name="show">
                <option value="all">{tx("Alles anzeigen", "Show everything")}</option>
                <option value="problems" selected={@filters["show"] == "problems"}>
                  {tx("Nur mit Handlungsbedarf", "Only what needs action")}
                </option>
              </select>
            </label>
            <label>
              <span class="srOnly">{tx("Gruppierung", "Grouping")}</span>
              <select name="group">
                <option value="all">{tx("Apps als Liste", "Apps as a list")}</option>
                <option value="account" selected={@grouped?}>{tx("Apps nach Konto", "Apps by account")}</option>
              </select>
            </label>
          </div>
        </form>

        <.adm_section
          id="store-accounts"
          title={tx("Konten", "Accounts")}
          description={
            tx(
              "Ein Konto ist ein Zugang zu App Store Connect oder zur Google Play Console. Öffne ein Konto, um es zu bearbeiten.",
              "An account is access to App Store Connect or the Google Play Console. Open an account to edit it."
            )
          }
        >
          <:status>
            <.status_pill :if={@problems > 0} tone="bad">
              {if @problems == 1,
                do: tx("1 Punkt offen", "1 open item"),
                else: tx("%{count} Punkte offen", "%{count} open items", count: @problems)}
            </.status_pill>
            <.status_pill :if={@problems == 0} tone="good">{tx("Alles in Ordnung", "All good")}</.status_pill>
          </:status>
          <p :if={@shown.accounts == []} class="fieldHint" id="stores-no-accounts">
            {tx("Kein Konto passt zum Filter.", "No account matches the filter.")}
          </p>
          <ul :if={@shown.accounts != []} class="stAccountGrid" id="store-account-list">
            <li :for={account <- @shown.accounts}>
              <.link
                navigate={Data.href(account)}
                class="stAccountCard"
                id={"store-account-#{account.store}-#{account.id}"}
                data-nav-transition="forward"
              >
                <span class="stAccountHead">
                  <.store_tag store={account.store} />
                  <.status_pill tone={elem(account.summary, 0)}>{t(@locale, elem(account.summary, 1))}</.status_pill>
                </span>
                <span class="stAccountName">{account.name}</span>
                <span class="stAccountMeta">
                  {if length(account.apps) == 1,
                    do: tx("1 App", "1 app"),
                    else: tx("%{count} Apps", "%{count} apps", count: length(account.apps))}
                </span>
                <span class="stAccountMarks" aria-hidden="true">
                  <span :for={check <- account.checks} title={t(@locale, check.label)}>
                    <.state_mark state={check.state} locale={@locale} />
                  </span>
                </span>
              </.link>
            </li>
          </ul>
        </.adm_section>

        <.adm_section
          :if={@data.duplicates != []}
          id="store-duplicates"
          title={tx("Doppelte Apps", "Duplicate apps")}
          description={
            tx(
              "Diese Apps gibt es zweimal, weil mehrere Konten Schlüssel für dasselbe Apple-Team sind. Ihre Reviews sind auf beide Einträge verteilt. Beim Zusammenführen bleibt je ein Eintrag mit allen Reviews, Entwürfen und Einstellungen, bevorzugt der unter dem Konto mit Verkaufszahlen.",
              "These apps exist twice because several accounts are keys for the same Apple team. Their reviews are split between both entries. Merging keeps one entry each with all reviews, drafts and settings, preferably the one under the account with sales data."
            )
          }
        >
          <:status>
            <.status_pill tone="warn">
              {if length(@data.duplicates) == 1,
                do: tx("1 App doppelt", "1 duplicate app"),
                else: tx("%{count} Apps doppelt", "%{count} duplicate apps", count: length(@data.duplicates))}
            </.status_pill>
          </:status>
          <p class="fieldHint" id="store-duplicates-names">
            {@data.duplicates |> Enum.map(&hd(&1).name) |> Enum.join(", ")}
          </p>
          <div class="inline">
            <.button
              id="store-duplicates-merge"
              phx-click="merge_duplicates"
              data-confirm={
                tx(
                  "Doppelte Apps jetzt zusammenführen? Das lässt sich nicht rückgängig machen.",
                  "Merge the duplicate apps now? This cannot be undone."
                )
              }
            >
              {tx("Zusammenführen", "Merge")}
            </.button>
          </div>
        </.adm_section>

        <.adm_section
          :if={@data.detached != []}
          id="store-detached"
          flush
          title={tx("Getrennte Verkaufsdaten", "Detached sales data")}
          description={
            tx(
              "Verkaufsdaten, die zu keinem Konto mehr gehören. Die Daten bleiben lesbar; du kannst sie wieder mit einem Konto verbinden oder löschen.",
              "Sales data that no longer belongs to an account. The data stays readable; you can attach it to an account again or delete it."
            )
          }
        >
          <div class="admList">
            <.link_row
              :for={source <- @data.detached}
              id={"store-detached-#{source.id}"}
              navigate={"/stores/sources/#{source.id}"}
            >
              <:title>{source.name}</:title>
              <:meta>
                {if source.store == "google_play",
                  do: "Google Play · Bucket",
                  else: tx("App Store · Vendor-Nummer", "App Store · vendor number")}
                <span class="admMono">{source.gcs_bucket || source.vendor_number}</span>
              </:meta>
              <:status>
                <.status_pill :if={source.demo}>{tx("Beispieldaten", "Sample data")}</.status_pill>
                <.status_pill :if={!source.demo} tone="warn">{tx("Getrennt", "Detached")}</.status_pill>
              </:status>
            </.link_row>
          </div>
        </.adm_section>

        <.adm_section
          id="store-apps"
          flush
          title="Apps"
          description={
            tx(
              "Was pro App eingerichtet ist. Ein Klick auf einen Eintrag führt direkt dorthin, wo du ihn änderst.",
              "What is set up per app. Click an entry to go straight to where you change it."
            )
          }
        >
          <:status>
            <.status_pill tone="info">
              {if @filtered?,
                do:
                  tx("%{shown} von %{total}", "%{shown} of %{total}", shown: length(@shown.apps), total: length(@data.apps)),
                else:
                  if(length(@data.apps) == 1,
                    do: tx("1 App", "1 app"),
                    else: tx("%{count} Apps", "%{count} apps", count: length(@data.apps))
                  )}
            </.status_pill>
          </:status>
          <%= if @shown.apps == [] do %>
            <.empty_state
              compact
              title={
                if @data.apps == [],
                  do: tx("Noch keine Apps", "No apps yet"),
                  else: tx("Keine App passt zum Filter", "No app matches the filter")
              }
              text={
                if @data.apps == [],
                  do:
                    tx(
                      "Öffne ein Konto und rufe dort seine Apps ab.",
                      "Open an account and fetch its apps there."
                    )
              }
            />
          <% else %>
            <div class="tableWrap stMatrixWrap">
              <table class="compact stMatrix" id="store-app-matrix">
                <thead>
                  <tr>
                    <th scope="col">App</th>
                    <th scope="col" title={tx("App-Store-Reviews", "App Store reviews")}>
                      <span class="stHeadLong">{tx("App-Store-Reviews", "App Store reviews")}</span>
                      <span class="stHeadShort">App Store</span>
                    </th>
                    <th scope="col" title={tx("Google-Play-Reviews", "Google Play reviews")}>
                      <span class="stHeadLong">{tx("Google-Play-Reviews", "Google Play reviews")}</span>
                      <span class="stHeadShort">Google Play</span>
                    </th>
                    <th scope="col" title={tx("Verkaufszahlen", "Sales")}>
                      <span class="stHeadLong">{tx("Verkaufszahlen", "Sales")}</span>
                      <span class="stHeadShort">{txc("short", "Verkauf", "Sales")}</span>
                    </th>
                    <th scope="col">{tx("Statistik", "Statistics")}</th>
                  </tr>
                </thead>
                <%= if @grouped? do %>
                  <tbody :for={{account, rows} <- Data.group_by_account(@shown.apps)} class="stGroup">
                    <tr class="stGroupRow">
                      <th colspan="5" scope="rowgroup">
                        <%= if account do %>
                          <.store_tag store={account.store} />
                          <.link navigate={Data.href(account)}>{account.name}</.link>
                        <% else %>
                          {tx("Ohne Konto", "Without account")}
                        <% end %>
                      </th>
                    </tr>
                    <.app_row :for={row <- rows} row={row} locale={@locale} />
                  </tbody>
                <% else %>
                  <tbody>
                    <.app_row :for={row <- @shown.apps} row={row} locale={@locale} />
                  </tbody>
                <% end %>
              </table>
            </div>
          <% end %>
        </.adm_section>
      <% end %>
    </Layouts.settings>
    """
  end
end
