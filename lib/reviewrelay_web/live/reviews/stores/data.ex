defmodule ReviewRelayWeb.StoresLive.Data do
  @moduledoc """
  View model of the store pages (`/stores`, `/stores/:store/:id`): one *store account* per App Store Connect
  connection and per Google Play connection, each with the apps it serves, its sales data source and a checklist of
  what works. The checklist replaces the separate states of connection, app polling and sales source: every entry
  says in plain words what works, what is missing and where to fix it.

  Check states: `:ok` (works), `:pending` (being set up, nothing to do), `:todo` (the user has to act), `:error`
  (something broke), `:off` (switched off on purpose), `:optional` (not set up, not needed for reviews).
  Texts are `{de, en}` pairs (`ReviewRelayWeb.I18n.tr/3`).
  """

  alias ReviewRelay.Reviews.{AppMerge, AppSettings, Connections}
  alias ReviewRelay.Sales.Sources
  alias ReviewRelayWeb.SalesLive.SourceSetup

  @type state :: :ok | :pending | :todo | :error | :off | :optional
  @problem_states [:error, :todo]

  @doc "Accounts (Apple first, then Google; each by name) and one row per app."
  def load(actor) do
    apps = AppSettings.apps(actor)
    sources = Sources.list(actor)
    statuses = Map.new(Sources.status(actor), &{&1.source.id, &1})

    accounts =
      Enum.map(Connections.list(actor), &apple_account(&1, apps, sources, statuses)) ++
        Enum.map(AppSettings.google_connections(actor), &google_account(&1, apps, sources, statuses))

    %{
      accounts: accounts,
      apps: Enum.map(apps, &app_row(&1, accounts)),
      duplicates: AppMerge.duplicate_groups(apps),
      detached: Enum.filter(sources, &detached?/1) |> Enum.map(&Map.put(&1, :status_entry, statuses[&1.id]))
    }
  end

  @doc """
  Sales sources that belong to no store account any more (disconnected, or their account was removed): the data is
  kept and stays readable; such a source is re-attached or deleted on its own page (`/stores/sources/:id`).
  """
  def detached?(%{store: "google_play", google_play_connection_id: id}), do: is_nil(id)
  def detached?(%{connection_id: id}), do: is_nil(id)

  @doc "The account of a loaded overview by store (apple or google) and id, or nil."
  def account(%{accounts: accounts}, store, id),
    do: Enum.find(accounts, &(to_string(&1.store) == store and &1.id == id))

  def href(%{store: store, id: id}, tab \\ nil),
    do: "/stores/#{store}/#{id}" <> if(tab, do: "?tab=#{tab}", else: "")

  @doc "Ids of the App Store accounts with a sales source: duplicate apps are merged into their copy."
  def sales_connection_ids(%{accounts: accounts}),
    do: for(%{store: :apple, source: %{}, id: id} <- accounts, do: id)

  def store_name(:apple), do: "App Store"
  def store_name(:google), do: "Google Play"

  # ------------------------------------------------------------------------------------------------ accounts

  defp apple_account(connection, apps, sources, statuses) do
    own = Enum.filter(apps, &(&1.connection_id == connection.id))
    source = Enum.find(sources, &(&1.store != "google_play" and &1.connection_id == connection.id))
    account = base(:apple, connection, own, source, statuses)

    checks =
      [
        access_check(account),
        apps_check(account),
        reviews_check(account, own, &account_app_state(account, &1))
      ] ++ sales_checks(account)

    finish(account, checks)
  end

  defp google_account(connection, apps, sources, statuses) do
    own = Enum.filter(apps, &(&1.google_play_connection_id == connection.id))
    source = Enum.find(sources, &(&1.store == "google_play" and &1.google_play_connection_id == connection.id))
    account = base(:google, connection, own, source, statuses)

    checks =
      [
        access_check(account),
        apps_check(account),
        reviews_check(account, own, &account_app_state(account, &1))
      ] ++ sales_checks(account)

    finish(account, checks)
  end

  defp base(store, connection, apps, source, statuses) do
    %{
      store: store,
      id: connection.id,
      name: connection.name,
      enabled: connection.enabled,
      last_error: connection.last_error,
      connection: connection,
      apps: apps,
      source: source,
      status: source && Map.get(statuses, source.id)
    }
  end

  defp finish(account, checks) do
    account
    |> Map.put(:checks, checks)
    |> Map.put(:summary, summary(account, checks))
  end

  @doc "Overall state of an account for its card: `{tone, {de, en}}`."
  def summary(%{enabled: false}, _checks), do: {"neutral", {"Deaktiviert", "Disabled"}}

  def summary(_account, checks) do
    errors = Enum.count(checks, &(&1.state == :error))
    todos = Enum.count(checks, &(&1.state == :todo))

    cond do
      errors == 1 -> {"bad", {"1 Problem", "1 problem"}}
      errors > 1 -> {"bad", {"#{errors} Probleme", "#{errors} problems"}}
      todos > 0 -> {"warn", {"#{todos} offen", "#{todos} to do"}}
      Enum.any?(checks, &(&1.state == :pending)) -> {"info", {"Wird eingerichtet", "Setting up"}}
      true -> {"good", {"Alles bereit", "All set"}}
    end
  end

  @doc "Number of checks that need the user (errors and to-dos)."
  def problem_count(%{checks: checks}), do: Enum.count(checks, &(&1.state in @problem_states))

  defp check(key, label, state, text, fix \\ nil),
    do: %{key: key, label: label, state: state, text: text, fix: fix}

  defp fix(account, tab, label, anchor \\ nil),
    do: %{href: href(account, tab) <> if(anchor, do: "##{anchor}", else: ""), label: label}

  defp access_check(%{enabled: false} = account),
    do:
      check(
        :access,
        {"Zugang", "Access"},
        :off,
        {"Das Konto ist deaktiviert: Reviews werden nicht abgefragt und Antworten nicht veröffentlicht.",
         "The account is disabled: reviews are not fetched and replies are not published."},
        fix(account, "access", {"Aktivieren", "Enable"})
      )

  defp access_check(%{last_error: error} = account) when is_binary(error) and error != "",
    do:
      check(
        :access,
        {"Zugang", "Access"},
        :error,
        {"Der Store hat die Zugangsdaten zuletzt abgelehnt oder war nicht erreichbar.",
         "The store last rejected the credentials or could not be reached."},
        fix(account, "access", {"Zugang prüfen", "Check access"})
      )

  defp access_check(%{store: :apple}),
    do: check(:access, {"Zugang", "Access"}, :ok, {"Der API-Schlüssel funktioniert.", "The API key works."})

  defp access_check(%{store: :google, apps: apps}) do
    text =
      if Enum.any?(apps, &(&1.google_last_polled_at && is_nil(&1.google_last_error))),
        do: {"Der Service-Account funktioniert.", "The service account works."},
        else:
          {"Der Service-Account ist gespeichert. Ob er funktioniert, zeigt der erste Abruf.",
           "The service account is stored. The first fetch shows whether it works."}

    check(:access, {"Zugang", "Access"}, :ok, text)
  end

  defp apps_check(%{apps: [], store: :apple} = account),
    do:
      check(
        :apps,
        {"Apps", "Apps"},
        :todo,
        {"Noch keine Apps abgerufen.", "No apps fetched yet."},
        fix(account, "apps", {"Apps abrufen", "Fetch apps"})
      )

  defp apps_check(%{apps: []} = account),
    do:
      check(
        :apps,
        {"Apps", "Apps"},
        :todo,
        {"Noch keine Apps verknüpft.", "No apps linked yet."},
        fix(account, "apps", {"Apps von Google Play laden", "Load apps from Google Play"})
      )

  defp apps_check(%{apps: apps}),
    do: check(:apps, {"Apps", "Apps"}, :ok, apps_text(length(apps)))

  defp apps_text(1), do: {"1 App", "1 app"}
  defp apps_text(n), do: {"#{n} Apps", "#{n} apps"}

  defp reviews_check(%{enabled: false}, _apps, _state),
    do:
      check(
        :reviews,
        {"Reviews lesen & beantworten", "Read & answer reviews"},
        :off,
        {"Aus, weil das Konto deaktiviert ist.", "Off because the account is disabled."}
      )

  defp reviews_check(account, apps, state_fun) do
    states = Enum.map(apps, &{&1, state_fun.(&1)})
    failing = for {app, :error} <- states, do: app.name
    active = Enum.count(states, fn {_app, state} -> state in [:ok, :pending] end)
    label = {"Reviews lesen & beantworten", "Read & answer reviews"}

    cond do
      apps == [] ->
        check(:reviews, label, :todo, {"Sobald Apps verknüpft sind.", "As soon as apps are linked."})

      failing != [] ->
        names = Enum.join(failing, ", ")

        check(
          :reviews,
          label,
          :error,
          {"Abruf fehlgeschlagen: #{names}", "Fetching failed: #{names}"},
          fix(account, "apps", {"Apps ansehen", "View apps"})
        )

      active == 0 and account.store == :google ->
        check(
          :reviews,
          label,
          :todo,
          {"Bei keiner App eingeschaltet.", "Not switched on for any app."},
          fix(account, "apps", {"Apps ansehen", "View apps"})
        )

      active == 0 ->
        check(:reviews, label, :off, {"Bei allen Apps pausiert.", "Paused for all apps."})

      Enum.all?(states, fn {_app, state} -> state != :ok end) ->
        check(
          :reviews,
          label,
          :pending,
          {"Der erste Abruf läuft in den nächsten Minuten.", "The first fetch runs within the next minutes."}
        )

      true ->
        check(:reviews, label, :ok, {"Läuft für #{active_text(active)}.", "Running for #{active_text_en(active)}."})
    end
  end

  defp active_text(1), do: "1 App"
  defp active_text(n), do: "#{n} Apps"
  defp active_text_en(1), do: "1 app"
  defp active_text_en(n), do: "#{n} apps"

  @doc """
  Review fetching of an app through `account`: everything is off while the account is disabled (an old error of
  the app is no longer relevant then).
  """
  def account_app_state(%{store: store, enabled: enabled}, app) do
    state = if store == :apple, do: apple_app_state(app), else: google_app_state(app)
    if not enabled and state != :none, do: :off, else: state
  end

  @doc "Review fetching of an app in the App Store."
  def apple_app_state(app) do
    cond do
      is_nil(app.connection_id) -> :none
      present?(app.last_error) -> :error
      not app.enabled -> :off
      app.last_polled_at -> :ok
      true -> :pending
    end
  end

  @doc "Review fetching of an app on Google Play."
  def google_app_state(app) do
    cond do
      is_nil(app.google_play_connection_id) or not present?(app.google_package_name) -> :none
      present?(app.google_last_error) -> :error
      not app.google_play_enabled or not app.enabled -> :off
      app.google_last_polled_at -> :ok
      true -> :pending
    end
  end

  # ------------------------------------------------------------------------------------------------ sales

  defp sales_checks(%{source: nil, store: store} = account) do
    text =
      if store == :apple,
        do:
          {"Nicht eingerichtet. Dafür brauchst du die Vendor-Nummer und einen API-Schlüssel mit der Rolle „Sales“.",
           "Not set up. You need the vendor number and an API key with the role Sales."},
        else:
          {"Nicht eingerichtet. Dafür brauchst du den Cloud-Storage-Bucket aus der Play Console.",
           "Not set up. You need the Cloud Storage bucket from the Play Console."}

    [
      check(
        :sales,
        {"Verkaufszahlen & Statistik", "Sales & statistics"},
        :optional,
        text,
        fix(account, "sales", {"Einrichten", "Set up"})
      )
    ]
  end

  defp sales_checks(%{store: :apple} = account) do
    [
      report_check(account, "sales", {"Downloads & Umsatz", "Downloads & revenue"}),
      report_check(account, "subscriptions", {"Abos", "Subscriptions"}),
      report_check(account, "finance", {"Auszahlungen", "Payouts"}),
      analytics_check(account)
    ]
  end

  defp sales_checks(account) do
    [
      report_check(account, "sales", {"Käufe & Umsatz", "Purchases & revenue"}),
      report_check(account, "finance", {"Auszahlungen", "Payouts"}),
      report_check(account, "analytics", {"Installationen", "Installs"})
    ]
  end

  defp report_check(%{source: source} = account, type, label) do
    cap = (source.capabilities || %{})[type]
    key = report_key(type)

    cond do
      source.status == "disconnected" ->
        check(
          key,
          label,
          :off,
          {"Import getrennt.", "Import disconnected."},
          fix(account, "sales", {"Ansehen", "View"})
        )

      not source.enabled ->
        check(key, label, :off, {"Import pausiert.", "Import paused."}, fix(account, "sales", {"Ansehen", "View"}))

      not SourceSetup.enabled?(source, type) ->
        check(
          key,
          label,
          :off,
          {"Ausgeschaltet.", "Switched off."},
          fix(account, "sales", {"Einschalten", "Switch on"})
        )

      cap == "forbidden" ->
        check(
          key,
          label,
          :error,
          permission_text(account.store, type),
          fix(account, "sales", {"So behebst du das", "How to fix"})
        )

      source.status in ["error", "attention"] and present?(source.last_error) ->
        check(
          key,
          label,
          :error,
          {"Der letzte Import ist fehlgeschlagen.", "The last import failed."},
          fix(account, "sales", {"Details", "Details"})
        )

      cap == "ok" and type == "sales" and source.sales_synced_through ->
        check(
          key,
          label,
          :ok,
          {"Daten bis #{Date.to_iso8601(source.sales_synced_through)}.",
           "Data through #{Date.to_iso8601(source.sales_synced_through)}."}
        )

      cap == "ok" ->
        check(key, label, :ok, {"Zugriff in Ordnung.", "Access is fine."})

      cap == "empty" ->
        check(
          key,
          label,
          :pending,
          {"Zugriff in Ordnung, der Store hat noch keine Daten geliefert.",
           "Access is fine; the store has not delivered data yet."}
        )

      true ->
        check(
          key,
          label,
          :pending,
          {"Der erste Import läuft; danach steht hier, ob der Zugriff reicht.",
           "The first import is running; afterwards this shows whether access is sufficient."},
          fix(account, "sales", {"Zugriff prüfen", "Check access"})
        )
    end
  end

  defp report_key("sales"), do: :sales
  defp report_key("subscriptions"), do: :subscriptions
  defp report_key("finance"), do: :finance
  defp report_key("analytics"), do: :analytics

  defp permission_text(:google, "finance"),
    do:
      {"Dem Service-Account fehlt in der Play Console die Berechtigung „Finanzdaten ansehen“.",
       "The service account lacks the permission “View financial data” in the Play Console."}

  defp permission_text(:google, "analytics"),
    do:
      {"Dem Service-Account fehlt in der Play Console die Berechtigung „Berichte herunterladen“.",
       "The service account lacks the permission “Download bulk reports” in the Play Console."}

  defp permission_text(:google, _type),
    do:
      {"Dem Service-Account fehlen in der Play Console „Finanzdaten ansehen“ und „Berichte herunterladen“.",
       "The service account lacks “View financial data” and “Download bulk reports” in the Play Console."}

  defp permission_text(:apple, "finance"),
    do: {"Dem API-Schlüssel fehlt die Rolle „Finance“ (oder Admin).", "The API key lacks the role Finance (or Admin)."}

  defp permission_text(:apple, _type),
    do:
      {"Dem API-Schlüssel fehlt die Rolle „Sales“ (oder Finance, Admin).",
       "The API key lacks the role Sales (or Finance, Admin)."}

  defp analytics_check(%{source: source} = account) do
    label = {"Seitenaufrufe & Impressionen", "Page views & impressions"}
    apps = (account.status && Map.get(account.status, :analytics_apps)) || []
    needs_admin = Enum.filter(apps, &(&1.state == "needs_admin"))
    cap = (source.capabilities || %{})["analytics"]

    cond do
      not source.enabled or source.status == "disconnected" ->
        check(
          :analytics,
          label,
          :off,
          {"Import pausiert.", "Import paused."},
          fix(account, "sales", {"Ansehen", "View"})
        )

      not source.analytics_enabled ->
        check(
          :analytics,
          label,
          :off,
          {"Ausgeschaltet.", "Switched off."},
          fix(account, "sales", {"Einschalten", "Switch on"})
        )

      cap == "forbidden" ->
        check(
          :analytics,
          label,
          :error,
          permission_text(:apple, "analytics"),
          fix(account, "sales", {"So behebst du das", "How to fix"})
        )

      needs_admin != [] ->
        names = Enum.map_join(needs_admin, ", ", & &1.name)

        check(
          :analytics,
          label,
          :todo,
          {"Apple muss einmalig um die Berichte gebeten werden; das darf nur ein Admin-Schlüssel (#{names}).",
           "Apple has to be asked once for the reports, which only an admin key may do (#{names})."},
          fix(account, "sales", {"Jetzt erledigen", "Do it now"}, "analytics")
        )

      apps != [] and Enum.all?(apps, &(&1.state == "active")) ->
        check(:analytics, label, :ok, {"Apple liefert die Berichte.", "Apple delivers the reports."})

      true ->
        check(
          :analytics,
          label,
          :pending,
          {"Apple bereitet die Berichte vor (meist 1–2 Tage).", "Apple is preparing the reports (usually 1–2 days)."}
        )
    end
  end

  # ------------------------------------------------------------------------------------------------ apps

  @doc """
  One row of the app matrix: the app, the accounts it belongs to and one cell per column
  (`:app_store`, `:google_play`, `:sales`, `:statistics`), each `%{state, text, href}`.
  """
  def app_row(app, accounts) do
    apple = app.connection_id && Enum.find(accounts, &(&1.store == :apple and &1.id == app.connection_id))

    google =
      app.google_play_connection_id &&
        Enum.find(accounts, &(&1.store == :google and &1.id == app.google_play_connection_id))

    own = Enum.reject([apple, google], &is_nil/1)

    cells = %{
      app_store: store_cell(app, apple, apple && account_app_state(apple, app)),
      google_play: google_cell(app, google),
      sales: sales_cell(own),
      statistics: statistics_cell(app, apple, google)
    }

    %{
      app: app,
      accounts: own,
      android_only: AppMerge.android_only?(app),
      cells: cells,
      problems: Enum.count(cells, fn {_k, cell} -> cell.state == :error end)
    }
  end

  defp store_cell(_app, nil, _state), do: %{state: :none, text: {"–", "–"}, href: nil}

  defp store_cell(_app, account, state),
    do: %{state: state, text: app_state_text(state), href: href(account, "apps")}

  defp google_cell(app, nil),
    do: %{state: :none, text: {"Nicht verknüpft", "Not linked"}, href: "/apps/#{app.id}#stores"}

  defp google_cell(app, account) do
    state = account_app_state(account, app)
    href = if state == :none, do: "/apps/#{app.id}#stores", else: href(account, "apps")
    %{state: state, text: app_state_text(state), href: href}
  end

  defp app_state_text(:ok), do: {"Aktiv", "Active"}
  defp app_state_text(:pending), do: {"Erster Abruf läuft", "First fetch pending"}
  defp app_state_text(:error), do: {"Fehler", "Error"}
  defp app_state_text(:off), do: {"Pausiert", "Paused"}
  defp app_state_text(:none), do: {"Kein Package-Name", "No package name"}

  defp sales_cell(accounts) do
    case Enum.filter(accounts, & &1.source) do
      [] ->
        target = List.first(accounts)
        %{state: :optional, text: {"Nicht eingerichtet", "Not set up"}, href: target && href(target, "sales")}

      with_source ->
        checks = Enum.map(with_source, fn account -> {account, Enum.find(account.checks, &(&1.key == :sales))} end)
        {account, worst} = Enum.max_by(checks, fn {_a, c} -> rank(c && c.state) end)
        state = (worst && worst.state) || :pending
        %{state: state, text: cell_text(state), href: href(account, "sales")}
    end
  end

  defp statistics_cell(app, apple, google) do
    apple_state =
      with %{source: %{} = source, status: status} <- apple,
           true <- source.analytics_enabled do
        entry = Enum.find((status && Map.get(status, :analytics_apps)) || [], &(&1.id == app.id))
        analytics_state(entry && entry.state)
      else
        _ -> nil
      end

    google_state =
      with %{source: %{} = source} <- google,
           true <- source.analytics_enabled do
        case (source.capabilities || %{})["analytics"] do
          "ok" -> :ok
          "forbidden" -> :error
          _ -> :pending
        end
      else
        _ -> nil
      end

    states = Enum.reject([apple_state, google_state], &is_nil/1)
    target = Enum.find([apple, google], & &1)

    case states do
      [] ->
        %{state: :optional, text: {"Nicht eingerichtet", "Not set up"}, href: target && href(target, "sales")}

      states ->
        state = Enum.max_by(states, &rank/1)
        account = if apple_state == state, do: apple, else: google
        %{state: state, text: cell_text(state), href: href(account, "sales") <> "#analytics"}
    end
  end

  defp analytics_state("active"), do: :ok
  defp analytics_state("needs_admin"), do: :todo
  defp analytics_state(state) when state in ["stopped", "missing"], do: :error
  defp analytics_state(_), do: :pending

  defp cell_text(:ok), do: {"Aktiv", "Active"}
  defp cell_text(:pending), do: {"Wird eingerichtet", "Setting up"}
  defp cell_text(:todo), do: {"Aktion nötig", "Action needed"}
  defp cell_text(:error), do: {"Problem", "Problem"}
  defp cell_text(:off), do: {"Aus", "Off"}
  defp cell_text(_), do: {"Nicht eingerichtet", "Not set up"}

  # Severity order for picking the cell state that matters most.
  defp rank(:error), do: 6
  defp rank(:todo), do: 5
  defp rank(:pending), do: 4
  defp rank(:ok), do: 3
  defp rank(:off), do: 2
  defp rank(:optional), do: 1
  defp rank(_), do: 0

  # ------------------------------------------------------------------------------------------------ filters

  @doc """
  Applies the hub filters: `q` (name, bundle id, package name, account name), `store` ("apple" | "google"),
  `problems` (only accounts / apps that need the user).
  """
  def filter(%{accounts: accounts, apps: rows}, params) do
    q = params |> Map.get("q", "") |> to_string() |> String.trim() |> String.downcase()
    store = params["store"]
    problems? = params["show"] == "problems"

    accounts =
      Enum.filter(accounts, fn account ->
        (store in [nil, ""] or to_string(account.store) == store) and
          (not problems? or problem_count(account) > 0) and
          (q == "" or matches?(account.name, q) or Enum.any?(account.apps, &app_matches?(&1, q)))
      end)

    rows =
      Enum.filter(rows, fn row ->
        row_in_store?(row, store) and (not problems? or row_problem?(row)) and
          (q == "" or app_matches?(row.app, q) or Enum.any?(row.accounts, &matches?(&1.name, q)))
      end)

    %{accounts: accounts, apps: rows}
  end

  defp row_in_store?(_row, store) when store in [nil, ""], do: true
  defp row_in_store?(row, "apple"), do: row.cells.app_store.state != :none
  defp row_in_store?(row, "google"), do: row.cells.google_play.state != :none or row.android_only
  defp row_in_store?(_row, _store), do: true

  defp row_problem?(row), do: Enum.any?(row.cells, fn {_k, cell} -> cell.state in @problem_states end)

  defp app_matches?(app, q),
    do: Enum.any?([app.name, app.bundle_id, app.google_package_name, app.apple_id], &matches?(&1, q))

  defp matches?(nil, _q), do: false
  defp matches?(value, q), do: value |> to_string() |> String.downcase() |> String.contains?(q)

  @doc "Rows grouped by their first account (App Store before Google Play); apps without one come last."
  def group_by_account(rows) do
    rows
    |> Enum.group_by(fn row -> List.first(row.accounts) end)
    |> Enum.sort_by(fn {account, _rows} -> if account, do: {0, account.name}, else: {1, ""} end)
  end

  defp present?(value), do: is_binary(value) and value != ""
end
