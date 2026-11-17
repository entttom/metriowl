defmodule ReviewRelayWeb.Sales.SettingsSalesLiveTest do
  @moduledoc """
  Sales data settings (admins): the tab `sales` of a store account (`/stores/apple/:id?tab=sales`, rendered by
  `ReviewRelayWeb.SalesLive.SourceSetup`), financial access (`/settings/sales/access`) and alert rules
  (`/settings/sales/alerts`). Covers the role hint and the connect form of the account, its validation, the report
  switches, step-up gating of disconnect, data deletion and financial access, the financial grant list (real
  `Sales.Access`), the localised refusals of the domain and the source panel with hand-built data. The former page
  `/settings/sales` only forwards to `/stores`.
  """
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.ReviewsFixtures, only: [asc_connection_fixture: 1, asc_connection_fixture: 2]
  import ReviewRelay.SalesFixtures

  alias ReviewRelay.Sales.{Access, Filters, SalesSource, Sources}
  alias ReviewRelay.SalesAppleFixtures
  alias ReviewRelayWeb.SalesLive.SourceSetup

  setup %{conn: conn} do
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    %{conn: conn, tenant: tenant, admin: admin, connection: asc_connection_fixture(tenant)}
  end

  defp open(conn, tenant, user, path, opts \\ []) do
    conn = log_in_user(conn, tenant, user)
    conn = if opts[:step_up], do: with_step_up(conn), else: conn
    {:ok, view, html} = live(conn, path)
    {view, html}
  end

  defp sales_path(connection), do: "/stores/apple/#{connection.id}?tab=sales"

  defp source!(tenant, id), do: Ash.get!(SalesSource, id, sys(tenant))

  defp sources(tenant, admin), do: Sources.list(ReviewRelay.Fixtures.actor(tenant, admin))

  defp text_of(html, selector) do
    html |> LazyHTML.from_fragment() |> LazyHTML.query(selector) |> LazyHTML.text()
  end

  describe "access" do
    test "only admins reach the pages", %{conn: conn, tenant: tenant, connection: connection} do
      for role <- ["viewer", "editor"],
          path <- [sales_path(connection), "/stores", "/settings/sales/access", "/settings/sales/alerts"] do
        user = user_with_role(tenant, role)
        result = build_conn() |> log_in_user(tenant, user) |> live(path)

        assert match?({:error, {kind, _}} when kind in [:redirect, :live_redirect], result),
               "#{role} #{path}: #{inspect(result)}"
      end

      assert {:error, {:redirect, %{to: "/login" <> _}}} = live(conn, sales_path(connection))
      assert {:error, {:redirect, %{to: "/login" <> _}}} = live(build_conn(), "/settings/sales/access")
    end

    test "the former page /settings/sales forwards to the store overview", %{conn: conn, tenant: tenant, admin: admin} do
      assert conn |> get("/settings/sales") |> redirected_to(308) == "/stores"
      assert build_conn() |> log_in_user(tenant, admin) |> get("/settings/sales") |> redirected_to(308) == "/stores"
    end

    test "an admin of another tenant sees only his own tenant's data", %{
      conn: conn,
      tenant: tenant,
      connection: connection
    } do
      other = TestTenants.b()
      user = user_with_role(tenant, "editor")
      grant_financial_fixture(tenant, user)
      source = source_fixture(tenant, %{connection_id: connection.id, vendor_number: "77123456"})

      {_view, html} = open(conn, other, TestTenants.admin(other), "/settings/sales/access")
      refute html =~ user.display_name

      {_view, html} = open(build_conn(), other, TestTenants.admin(other), "/stores")
      refute html =~ connection.id
      refute html =~ source.vendor_number

      # the store account of tenant A does not exist for B
      assert_error_sent 404, fn ->
        build_conn() |> log_in_user(other, TestTenants.admin(other)) |> get(sales_path(connection))
      end
    end
  end

  describe "sales tab without a source" do
    test "explains the roles of the API key and offers the connect form of this account in German", %{
      conn: conn,
      tenant: tenant,
      admin: admin,
      connection: connection
    } do
      {view, html} = open(conn, tenant, admin, sales_path(connection))

      assert has_element?(view, "#sales-source")
      assert html =~ "Verkaufszahlen &amp; Statistik einrichten"
      assert has_element?(view, "#sales-roles", "Welche Rolle braucht der API-Schlüssel?")
      assert has_element?(view, "#sales-roles li", "Auszahlungen: „Finance“ (oder Admin).")
      assert has_element?(view, "#connect-source")
      assert has_element?(view, ~s(#connect-source input[type=hidden][name=connection_id][value="#{connection.id}"]))
      assert has_element?(view, "#connect-source input[name=vendor_number]")
      assert has_element?(view, "#connect-source button[type=submit]", "Verkaufsdaten verbinden")

      # one switch per report type, sales and subscriptions on by default
      assert has_element?(view, "#connect-source [data-report-type=sales] input[name=sales_enabled][checked]")
      assert has_element?(view, "#connect-source [data-report-type=subscriptions] input[checked]")
      refute has_element?(view, "#connect-source [data-report-type=finance] input[checked]")
      refute has_element?(view, "#connect-source [data-report-type=analytics] input[checked]")
      # no access pills before a source exists
      refute has_element?(view, "#connect-source .stReportAccess")
    end

    test "a disabled account says what to do first instead of offering the form", %{
      conn: conn,
      tenant: tenant,
      admin: admin
    } do
      disabled = asc_connection_fixture(tenant, %{enabled: false})
      {view, html} = open(conn, tenant, admin, sales_path(disabled))

      assert html =~ "Das Konto ist deaktiviert. Aktiviere es, um Verkaufszahlen einzurichten."
      refute has_element?(view, "#connect-source")
      assert has_element?(view, ~s(#sales-source a[href="/stores/apple/#{disabled.id}?tab=access"]))
    end
  end

  describe "connect form" do
    test "validates before anything is sent", %{conn: conn, tenant: tenant, admin: admin, connection: connection} do
      {view, _} = open(conn, tenant, admin, sales_path(connection))

      html = view |> form("#connect-source", %{"vendor_number" => "abc"}) |> render_submit()
      assert html =~ "Die Vendor-Nummer besteht nur aus Ziffern (4 bis 12)."
      assert has_element?(view, "#connect-source")

      # a forged submission without the account is refused as well
      html = render_hook(view, "connect", %{"connection_id" => "", "vendor_number" => "88123456"})
      assert html =~ "Wähle eine App-Store-Connect-Verbindung."

      assert sources(tenant, admin) == []
    end

    test "a valid submission connects the sales data of this account and shows its panel", %{
      conn: conn,
      tenant: tenant,
      admin: admin,
      connection: connection
    } do
      {view, _} = open(conn, tenant, admin, sales_path(connection))

      html =
        view
        |> form("#connect-source", %{
          "vendor_number" => "88123456",
          "history_from" => Date.to_iso8601(Date.add(Filters.pacific_today(), -30)),
          "finance_enabled" => "1"
        })
        |> render_submit()

      assert html =~ "Quelle verbunden. Der erste Import startet beim nächsten Sync-Durchlauf."
      assert [source] = sources(tenant, admin)
      assert source.connection_id == connection.id
      assert source.vendor_number == "88123456"
      assert source.finance_enabled
      assert source.history_from == Date.add(Filters.pacific_today(), -30)

      refute has_element?(view, "#connect-source")
      assert has_element?(view, "#source-#{source.id}", "88123456")
      assert has_element?(view, "#source-#{source.id}", "Erster Import steht aus")
    end

    test "an invalid history date is reported", %{conn: conn, tenant: tenant, admin: admin, connection: connection} do
      {view, _} = open(conn, tenant, admin, sales_path(connection))

      html =
        view
        |> form("#connect-source", %{"vendor_number" => "88123456"})
        |> render_submit(%{"history_from" => "31.02.2026"})

      assert html =~ "Gib ein gültiges Datum ein."
      assert sources(tenant, admin) == []
    end
  end

  describe "source actions" do
    setup %{tenant: tenant} do
      SalesAppleFixtures.setup_source(tenant, %{vendor_number: "88123456", status: "ok"})
    end

    test "check access, analytics request and re-import show the domain's answer", %{
      conn: conn,
      tenant: tenant,
      admin: admin,
      connection: connection
    } do
      {view, _} = open(conn, tenant, admin, sales_path(connection))

      assert render_hook(view, "check_access", %{"id" => "x"}) =~ "flash"
      assert render_hook(view, "request_analytics", %{"id" => "x"}) =~ "flash"

      yesterday = Date.to_iso8601(Date.add(Filters.pacific_today(), -1))
      assert render_hook(view, "resync", %{"source_id" => "x", "from" => yesterday, "to" => yesterday}) =~ "flash"
    end

    test "check access asks the store and shows the result per report type", %{
      conn: conn,
      tenant: tenant,
      admin: admin,
      connection: connection,
      source: source
    } do
      SalesAppleFixtures.stub_apple(fn _ -> {:status, 403} end)
      {view, _} = open(conn, tenant, admin, sales_path(connection))

      html = view |> element("#update-#{source.id} button[phx-click=check_access]") |> render_click()
      assert html =~ "Zugriff geprüft."
      assert has_element?(view, "#update-#{source.id} [data-report-type=sales]", "Berechtigung fehlt")
      assert has_element?(view, "#update-#{source.id} [data-report-type=sales] .stReportFix", "Sales")
      assert source!(tenant, source.id).capabilities_json =~ "forbidden"
    end

    test "the report switches and the import switch are saved", %{
      conn: conn,
      tenant: tenant,
      admin: admin,
      connection: connection,
      source: source
    } do
      # paused, only sales on (LiveViewTest cannot uncheck a box, so the test switches things on)
      source
      |> Ash.Changeset.for_update(
        :update,
        %{enabled: false, subscriptions_enabled: false, finance_enabled: false, analytics_enabled: false},
        sys(tenant)
      )
      |> Ash.update!(sys(tenant))

      {view, _} = open(conn, tenant, admin, sales_path(connection))
      refute has_element?(view, "#source-#{source.id} [data-analytics-requests]")

      html =
        view
        |> form("#update-#{source.id}", %{"finance_enabled" => "1", "analytics_enabled" => "1"})
        |> render_submit()

      assert html =~ "Einstellungen gespeichert."
      saved = source!(tenant, source.id)
      # the hidden import switch keeps the source paused
      refute saved.enabled
      assert saved.sales_enabled and saved.finance_enabled and saved.analytics_enabled
      refute saved.subscriptions_enabled

      # the analytics requests appear once analytics is switched on
      assert has_element?(view, "#source-#{source.id} [data-analytics-requests] button", "Apple jetzt bitten")

      # the advanced form switches the import on again, sets the history and keeps the report switches
      history = Date.to_iso8601(Date.add(Filters.pacific_today(), -100))

      view
      |> form("#history-#{source.id}", %{"enabled" => "1", "history_from" => history})
      |> render_submit()

      saved = source!(tenant, source.id)
      assert saved.enabled
      assert saved.sales_enabled and saved.finance_enabled and saved.analytics_enabled
      refute saved.subscriptions_enabled
      assert Date.to_iso8601(saved.history_from) == history
    end

    test "a re-import of a valid period is requested", %{
      conn: conn,
      tenant: tenant,
      admin: admin,
      connection: connection,
      source: source
    } do
      {view, _} = open(conn, tenant, admin, sales_path(connection))
      day = Date.to_iso8601(Date.add(Filters.pacific_today(), -3))

      html = view |> form("#resync-#{source.id}", %{"from" => day, "to" => day}) |> render_submit()
      assert html =~ "Neuimport angefordert. Er läuft beim nächsten Sync-Durchlauf."
    end

    test "re-import ranges are validated: no today, at most one year back, valid dates", %{
      conn: conn,
      tenant: tenant,
      admin: admin,
      connection: connection
    } do
      {view, _} = open(conn, tenant, admin, sales_path(connection))
      today = Filters.pacific_today()

      assert render_hook(view, "resync", %{
               "source_id" => "x",
               "from" => Date.to_iso8601(today),
               "to" => Date.to_iso8601(today)
             }) =~
               "Apple hat für heute noch keinen Bericht."

      old = Date.to_iso8601(Date.add(today, -400))

      assert render_hook(view, "resync", %{
               "source_id" => "x",
               "from" => old,
               "to" => Date.to_iso8601(Date.add(today, -2))
             }) =~
               "innerhalb der letzten 365 Tage"

      assert render_hook(view, "resync", %{"source_id" => "x", "from" => "", "to" => ""}) =~
               "Gib einen gültigen Zeitraum ein."
    end

    test "disconnect and deleting all data need the step-up", %{
      conn: conn,
      tenant: tenant,
      admin: admin,
      connection: connection,
      source: source
    } do
      {view, _} = open(conn, tenant, admin, sales_path(connection))

      # without the 10-minute window and without inline confirmation nothing reaches the domain
      html = view |> form("#purge-#{source.id}") |> render_submit()
      assert html =~ "flash"
      view |> form("#disconnect-#{source.id}") |> render_submit()
      assert source!(tenant, source.id).status == "ok"

      # inside the step-up window: deleting all data
      {stepped, _} = open(build_conn(), tenant, admin, sales_path(connection), step_up: true)
      html = stepped |> form("#purge-#{source.id}") |> render_submit()
      assert html =~ "Die Quelle und alle importierten Daten wurden gelöscht."
      assert sources(tenant, admin) == []
      # the account can connect its sales data again
      assert has_element?(stepped, "#connect-source")
    end

    test "disconnecting inside the step-up window stops the import and keeps the data", %{
      conn: conn,
      tenant: tenant,
      admin: admin,
      connection: connection,
      source: source
    } do
      {stepped, _} = open(conn, tenant, admin, sales_path(connection), step_up: true)
      html = stepped |> form("#disconnect-#{source.id}") |> render_submit()
      assert html =~ "Die Quelle wurde getrennt. Importierte Daten bleiben erhalten."
      assert source!(tenant, source.id).status == "disconnected"

      # The kept data stays manageable: the account page points to the detached data, the overview lists it, and
      # its own page attaches it to the account again (history kept) or deletes it.
      assert has_element?(stepped, "#sales-detached-hint a[href='/stores/sources/#{source.id}']")

      {overview, _} = open(build_conn(), tenant, admin, "/stores", step_up: true)
      assert has_element?(overview, "#store-detached-#{source.id}")

      {detached, _} = open(build_conn(), tenant, admin, "/stores/sources/#{source.id}", step_up: true)
      assert has_element?(detached, "#purge-#{source.id}")

      {:error, {:live_redirect, %{to: to}}} =
        detached |> form("#reattach-form", %{account_id: connection.id}) |> render_submit()

      assert to == sales_path(connection)
      assert %{connection_id: connection_id, status: status} = source!(tenant, source.id)
      assert connection_id == connection.id
      assert status != "disconnected"
    end

    test "detached sales data can be deleted on its own page", %{
      tenant: tenant,
      admin: admin,
      connection: connection,
      source: source
    } do
      {stepped, _} = open(build_conn(), tenant, admin, sales_path(connection), step_up: true)
      stepped |> form("#disconnect-#{source.id}") |> render_submit()

      {detached, _} = open(build_conn(), tenant, admin, "/stores/sources/#{source.id}", step_up: true)

      {:error, {:live_redirect, %{to: "/stores"}}} = detached |> form("#purge-#{source.id}") |> render_submit()
      assert sources(tenant, admin) == []
    end

    test "an attached or another tenant's source has no detached page", %{
      conn: conn,
      tenant: tenant,
      admin: admin,
      source: source
    } do
      conn = log_in_user(conn, tenant, admin)
      assert {:error, {:live_redirect, %{to: "/stores"}}} = live(conn, "/stores/sources/#{source.id}")

      other = ReviewRelay.SalesFixtures.source_fixture(TestTenants.b(), %{})

      assert_raise ReviewRelayWeb.ReviewsLive.NotFoundError, fn ->
        live(conn, "/stores/sources/#{other.id}")
      end
    end

    test "the destructive buttons carry a confirmation and the step-up fields", %{tenant: tenant, admin: admin} do
      html = render_component(&SourceSetup.source_panel/1, panel_assigns(tenant, admin))

      assert html =~ "Gefahrenbereich"
      assert html =~ "stepUpPassword"
      assert html =~ ~s(data-confirm="Die Quelle „Apple DE“ und alle importierten Daten endgültig löschen?")
      assert html =~ "Alle Daten löschen"
    end
  end

  describe "source panel" do
    test "access per report type, freshness, errors and no secrets", %{tenant: tenant, admin: admin} do
      html = render_component(&SourceSetup.source_panel/1, panel_assigns(tenant, admin))

      assert html =~ "88123456"
      assert html =~ "Braucht Aufmerksamkeit"
      assert text_of(html, "[data-report-type=sales] .stReportAccess") =~ "Zugriff in Ordnung"
      assert text_of(html, "[data-report-type=subscriptions] .stReportAccess") =~ "Noch keine Daten vom Store"
      assert text_of(html, "[data-report-type=finance] .stReportAccess") =~ "Berechtigung fehlt"
      assert text_of(html, "[data-report-type=analytics] .stReportAccess") =~ "Noch nicht geprüft"

      assert text_of(html, "[data-report-type=finance] .stReportFix") =~
               "Dem API-Schlüssel fehlt die Rolle „Finance“ (oder Admin)."

      assert text_of(html, ".stReportFix") =~ "Finance"
      refute text_of(html, "[data-report-type=sales]") =~ "Dem API-Schlüssel fehlt"
      assert html =~ "2 Berichtstage im Rückstand"
      assert html =~ "Technische Details"
      assert html =~ "Zugriff auf Finanzberichte verweigert"
      assert html =~ "Apple jetzt bitten"
      assert html =~ ~s(name="source_id")
      refute html =~ "PRIVATE KEY"

      first = put_in(panel_assigns(tenant, admin)[:source][:status], "new")
      assert render_component(&SourceSetup.source_panel/1, first) =~ "Erster Import steht aus"
    end
  end

  describe "analytics requests" do
    test "the panel names apps by state and offers the one-off admin key", %{tenant: tenant, admin: admin} do
      assigns = panel_assigns(tenant, admin)

      apps = [
        %{id: "a1", name: "Pulse", apple_id: "1", state: "active"},
        %{id: "a2", name: "Zeta", apple_id: "2", state: "needs_admin"},
        %{id: "a3", name: "Neu", apple_id: "3", state: "pending"}
      ]

      html =
        render_component(
          &SourceSetup.source_panel/1,
          Keyword.update!(assigns, :status, &Map.put(&1, :analytics_apps, apps))
        )

      assert text_of(html, "[data-analytics-active]") =~ "Apple liefert die Berichte für: Pulse"
      assert text_of(html, "[data-analytics-pending]") =~ "Apple bereitet die Berichte vor für: Neu."
      assert text_of(html, "[data-analytics-needs-admin]") =~ "Noch offen: Zeta."
      refute text_of(html, "[data-analytics-needs-admin]") =~ "Pulse"
      assert html =~ "Einmalig einen Admin-Schlüssel verwenden"
      assert html =~ ~s(id="admin-key-s1" open)
      assert html =~ ~s(name="private_key")

      quiet = render_component(&SourceSetup.source_panel/1, assigns)
      refute quiet =~ "data-analytics-needs-admin"
      refute quiet =~ ~s(id="admin-key-s1" open)
    end

    test "submitting a one-off admin key creates the requests and never shows the key again", %{
      conn: conn,
      tenant: tenant,
      admin: admin
    } do
      %{source: source, connection: connection} = SalesAppleFixtures.setup_source(tenant, %{analytics_enabled: true})
      pem = ReviewRelay.ReviewsFixtures.ec_private_key_pem()

      SalesAppleFixtures.stub_apple(fn
        %{method: "GET", path: "/v1/apps/" <> _} -> {:json, 200, %{data: []}}
        %{method: "POST"} -> {:json, 201, %{data: %{id: "req-1", attributes: %{accessType: "ONGOING"}}}}
        _ -> {:status, 404}
      end)

      {view, _} = open(conn, tenant, admin, sales_path(connection))

      html =
        view
        |> form("#admin-key-form-#{source.id}", %{
          "issuer_id" => "69a6de70-03db-47e3-e053-5b8c7c11a4d1",
          "key_id" => "ADMIN12345",
          "private_key" => pem
        })
        |> render_submit()

      assert html =~ "Analytics-Anfragen mit dem Admin-Schlüssel angelegt (1 Apps)."
      refute html =~ "ADMIN12345"
      refute html =~ pem |> String.split("\n") |> Enum.at(1)
      assert [%{method: "POST"}] = Enum.filter(SalesAppleFixtures.requests(), &(&1.method == "POST"))
    end

    test "an invalid one-off key is a friendly error", %{conn: conn, tenant: tenant, admin: admin} do
      %{source: source, connection: connection} = SalesAppleFixtures.setup_source(tenant, %{analytics_enabled: true})
      {view, _} = open(conn, tenant, admin, sales_path(connection))

      html =
        view
        |> form("#admin-key-form-#{source.id}", %{"issuer_id" => "x", "key_id" => "y", "private_key" => "z"})
        |> render_submit()

      assert html =~ "Bitte die Issuer-ID des Admin-Schlüssels angeben"
    end
  end

  describe "financial access" do
    test "granting needs the step-up and is audited; the person then appears and can be withdrawn", %{
      conn: conn,
      tenant: tenant,
      admin: admin
    } do
      person = user_with_role(tenant, "editor")
      actor = ReviewRelay.Fixtures.actor(tenant, admin)

      {view, html} = open(conn, tenant, admin, "/settings/sales/access")
      assert html =~ "Außer Admins hat niemand Finanzzugriff."
      assert has_element?(view, "#grant-access select option", person.display_name)
      refute has_element?(view, "#grant-access select option", admin.display_name)

      # no step-up: refused
      view |> form("#grant-access", %{"user_id" => person.id}) |> render_submit()
      assert {:ok, []} = Access.list_grants(actor)
      refute Access.granted?(tenant.id, person.id)

      # inside the step-up window
      {stepped, _} = open(build_conn(), tenant, admin, "/settings/sales/access", step_up: true)
      html = stepped |> form("#grant-access", %{"user_id" => person.id}) |> render_submit()

      assert html =~ "Finanzzugriff erteilt."
      assert Access.granted?(tenant.id, person.id)
      assert has_element?(stepped, ~s(ul[aria-label="Personen mit Finanzzugriff"] li), person.display_name)
      refute has_element?(stepped, "#grant-access select option", person.display_name)

      html = stepped |> form("#revoke-#{person.id}") |> render_submit()
      assert html =~ "Finanzzugriff entzogen."
      refute Access.granted?(tenant.id, person.id)
    end

    test "withdrawing needs the step-up too", %{conn: conn, tenant: tenant, admin: admin} do
      person = user_with_role(tenant, "editor")
      grant_financial_fixture(tenant, person)

      {view, _} = open(conn, tenant, admin, "/settings/sales/access")
      view |> form("#revoke-#{person.id}") |> render_submit()
      assert Access.granted?(tenant.id, person.id)
    end

    test "choosing nobody is a friendly error", %{conn: conn, tenant: tenant, admin: admin} do
      {view, _} = open(conn, tenant, admin, "/settings/sales/access", step_up: true)
      html = view |> form("#grant-access", %{"user_id" => ""}) |> render_submit()
      assert html =~ "Wähle zuerst eine Person."
    end

    test "grants of the other tenant are not listed", %{conn: conn, tenant: tenant, admin: admin} do
      other = TestTenants.b()
      stranger = user_with_role(other, "editor")
      grant_financial_fixture(other, stranger)

      {_view, html} = open(conn, tenant, admin, "/settings/sales/access")
      refute html =~ stranger.display_name
    end
  end

  describe "alert rules" do
    test "page, validation of the rule form and the domain's answer", %{conn: conn, tenant: tenant, admin: admin} do
      {view, html} = open(conn, tenant, admin, "/settings/sales/alerts")

      assert html =~ "Warnregeln"
      assert html =~ "So funktionieren Warnungen"
      assert has_element?(view, "#add-rule")
      # the former back link to /settings/sales is gone (that page only forwards to /stores now)
      refute has_element?(view, ~s(a[href="/settings/sales"]))

      # the limits and messages are the domain's (`Alerts.save_rule/2`), not a second set in the page
      bad = view |> form("#add-rule", %{"threshold_pct" => "abc"}) |> render_submit()
      assert bad =~ "Der Schwellenwert muss größer als 0 und höchstens 100 Prozent sein."

      bad = view |> form("#add-rule", %{"cooldown_hours" => "-3"}) |> render_submit()
      assert bad =~ "Die Wartezeit muss zwischen 0 und 2160 Stunden liegen."

      ok = view |> form("#add-rule", %{"kind" => "download_change", "threshold_pct" => "25"}) |> render_submit()
      assert ok =~ "Warnregel gespeichert." or ok =~ "noch nicht verfügbar"

      # values the domain allows are not refused by the page (history up to 730 days, cooldown up to 2160 hours)
      ok =
        view
        |> form("#add-rule", %{"kind" => "post_release", "min_history_days" => "500", "cooldown_hours" => "1000"})
        |> render_submit()

      assert ok =~ "Warnregel gespeichert."
      assert %{min_history_days: 500, cooldown_hours: 1000} = rule(tenant, admin, "post_release")
    end

    test "the rule for import failures can be saved (it has no threshold, sample or history)", %{
      conn: conn,
      tenant: tenant,
      admin: admin
    } do
      {view, _html} = open(conn, tenant, admin, "/settings/sales/alerts")

      refute has_element?(view, "#rule-sync_failure-all input[name=threshold_pct]")
      refute has_element?(view, "#rule-sync_failure-all input[name=min_sample]")
      assert has_element?(view, "#rule-sync_failure-all input[name=cooldown_hours]")

      html =
        view
        |> form("#rule-sync_failure-all", %{"cooldown_hours" => "12", "min_severity" => "critical"})
        |> render_submit()

      assert html =~ "Warnregel gespeichert."

      assert %{cooldown_hours: 12, min_severity: "critical", enabled: true, threshold_pct: nil} =
               rule(tenant, admin, "sync_failure")
    end
  end

  # ---------------------------------------------------------------------------------------------- helpers

  defp rule(tenant, user, kind) do
    tenant
    |> ReviewRelay.Fixtures.actor(user)
    |> ReviewRelay.Sales.Alerts.list_rules()
    |> Enum.find(&(&1.kind == kind and is_nil(&1.app_id)))
  end

  defp panel_assigns(_tenant, _admin) do
    source = %{
      id: "s1",
      store: "apple",
      name: "Apple DE",
      connection_id: "c1",
      vendor_number: "88123456",
      gcs_bucket: nil,
      enabled: true,
      sales_enabled: true,
      subscriptions_enabled: true,
      finance_enabled: true,
      analytics_enabled: true,
      demo: false,
      status: "attention",
      capabilities: %{
        "sales" => "ok",
        "subscriptions" => "empty",
        "finance" => "forbidden",
        "analytics" => "unknown",
        "checked_at" => "2026-11-04T09:00:00Z"
      },
      sales_synced_through: ~D[2026-11-01],
      history_from: ~D[2025-11-05],
      finance_synced_through: "2026-09",
      last_sync_started_at: nil,
      last_success_at: ~U[2026-11-03 08:00:00Z],
      last_error: "Zugriff auf Finanzberichte verweigert",
      last_error_code: nil,
      last_error_at: ~U[2026-11-04 08:00:00Z],
      rate_limited_until: nil,
      analytics: %{},
      resync_requested_at: nil,
      created_at: ~U[2026-10-01 08:00:00Z]
    }

    [
      source: source,
      status: %{
        source: source,
        freshness: %{state: :stale, data_through: ~D[2026-11-01], days_behind: 2, last_success_at: nil},
        gaps: [~D[2026-10-20]],
        pending_imports: 1,
        last_error: source.last_error
      },
      locale: "de",
      today: ~D[2026-11-04],
      step_up_active: false,
      current_actor: %ReviewRelay.Actor{kind: :user, role: "admin", user: %{email: "admin@example.test"}}
    ]
  end
end
