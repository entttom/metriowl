defmodule ReviewRelayWeb.Sales.SettingsSalesLiveTest do
  @moduledoc """
  `/settings/sales` and `/settings/sales/alerts` (admins): guidance, the connect form and its validation, step-up
  gating of disconnect, data deletion and financial access, the financial grant list (real `Sales.Access`), the
  localised refusals of the domain stubs and the source panel with hand-built data.
  """
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.ReviewsFixtures, only: [asc_connection_fixture: 1]
  import ReviewRelay.SalesFixtures

  alias ReviewRelay.Sales.{Access, Filters}
  alias ReviewRelayWeb.SettingsLive.Sales, as: SettingsSales

  setup %{conn: conn} do
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    %{conn: conn, tenant: tenant, admin: admin}
  end

  defp open(conn, tenant, user, path \\ "/settings/sales", opts \\ []) do
    conn = log_in_user(conn, tenant, user)
    conn = if opts[:step_up], do: with_step_up(conn), else: conn
    {:ok, view, html} = live(conn, path)
    {view, html}
  end

  describe "access" do
    test "only admins reach the pages", %{conn: conn, tenant: tenant} do
      for role <- ["viewer", "editor"], path <- ["/settings/sales", "/settings/sales/alerts"] do
        user = user_with_role(tenant, role)
        result = build_conn() |> log_in_user(tenant, user) |> live(path)

        assert match?({:error, {kind, _}} when kind in [:redirect, :live_redirect], result),
               "#{role} #{path}: #{inspect(result)}"
      end

      assert {:error, {:redirect, %{to: "/login" <> _}}} = live(conn, "/settings/sales")
    end

    test "an admin of another tenant sees only his own tenant's data", %{conn: conn, tenant: tenant} do
      other = TestTenants.b()
      user = user_with_role(tenant, "editor")
      grant_financial_fixture(tenant, user)

      {_view, html} = open(conn, other, TestTenants.admin(other))
      refute html =~ user.display_name
    end
  end

  describe "page" do
    test "explains roles, shows the empty source list and the connect form in German", %{
      conn: conn,
      tenant: tenant,
      admin: admin
    } do
      {view, html} = open(conn, tenant, admin)

      assert html =~ "Verkaufsdaten"
      assert html =~ "Rollen und Berechtigungen"
      assert html =~ "Vertrieb und Berichte"

      assert html =~
               "Die einmalige Analytics-Berichtsanfrage bei Apple anzulegen braucht die Admin-Rolle des API-Schlüssels."

      assert html =~ "Keine Quelle verbunden"
      assert html =~ "Quelle verbinden"
      assert has_element?(view, ~s(a[href="/settings/sales/alerts"]), "Warnregeln")
      assert has_element?(view, "#connect-source")
    end

    test "without an App Store Connect connection the form says what to do first", %{
      conn: conn,
      tenant: tenant,
      admin: admin
    } do
      {view, html} = open(conn, tenant, admin)
      assert html =~ "Keine App-Store-Connect-Verbindung"
      assert has_element?(view, ~s(#connect-source button[type=submit][disabled]))

      asc_connection_fixture(tenant)
      {view, html} = open(build_conn(), tenant, admin)
      refute html =~ "Keine App-Store-Connect-Verbindung"
      refute has_element?(view, ~s(#connect-source button[type=submit][disabled]))
      assert has_element?(view, "#connect-source select[name=connection_id] option", "ASC")
    end
  end

  describe "connect form" do
    test "validates before anything is sent", %{conn: conn, tenant: tenant, admin: admin} do
      {view, _} = open(conn, tenant, admin)

      html = view |> form("#connect-source", %{"vendor_number" => "abc"}) |> render_submit()
      assert html =~ "Bitte prüfe die markierten Felder."
      assert html =~ "Wähle eine App-Store-Connect-Verbindung."
      assert html =~ "Die Vendor-Nummer besteht nur aus Ziffern (4 bis 12)."
      assert html =~ ~s(aria-invalid="true")
    end

    test "a valid submission reaches the domain and its answer is shown localised", %{
      conn: conn,
      tenant: tenant,
      admin: admin
    } do
      connection = asc_connection_fixture(tenant)
      {view, _} = open(conn, tenant, admin)

      html =
        view
        |> form("#connect-source", %{
          "connection_id" => connection.id,
          "vendor_number" => "88123456",
          "name" => "Apple DE",
          "history_from" => Date.to_iso8601(Date.add(Filters.pacific_today(), -30)),
          "finance_enabled" => "1"
        })
        |> render_submit()

      refute html =~ "Bitte prüfe die markierten Felder."
      assert html =~ "Quelle verbunden" or html =~ "noch nicht verfügbar"
      assert has_element?(view, ".flash")
    end

    test "an invalid history date is reported", %{conn: conn, tenant: tenant, admin: admin} do
      connection = asc_connection_fixture(tenant)
      {view, _} = open(conn, tenant, admin)

      html =
        view
        |> form("#connect-source", %{"connection_id" => connection.id, "vendor_number" => "88123456"})
        |> render_submit(%{"history_from" => "31.02.2026"})

      assert html =~ "Gib ein gültiges Datum ein."
    end
  end

  describe "source actions" do
    test "check access, analytics request and re-import show the domain's answer", %{
      conn: conn,
      tenant: tenant,
      admin: admin
    } do
      {view, _} = open(conn, tenant, admin)

      assert render_hook(view, "check_access", %{"id" => "x"}) =~ "flash"
      assert render_hook(view, "request_analytics", %{"id" => "x"}) =~ "flash"

      yesterday = Date.to_iso8601(Date.add(Filters.pacific_today(), -1))
      assert render_hook(view, "resync", %{"source_id" => "x", "from" => yesterday, "to" => yesterday}) =~ "flash"
    end

    test "re-import ranges are validated: no today, at most one year back, valid dates", %{
      conn: conn,
      tenant: tenant,
      admin: admin
    } do
      {view, _} = open(conn, tenant, admin)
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

    test "disconnect and deleting all data need the step-up", %{conn: conn, tenant: tenant, admin: admin} do
      {view, _} = open(conn, tenant, admin)

      # without the 10-minute window and without inline confirmation nothing reaches the domain
      html = render_hook(view, "purge", %{"source_id" => "x"})
      assert html =~ "flash"
      refute html =~ "noch nicht verfügbar"

      html = render_hook(view, "disconnect", %{"source_id" => "x"})
      refute html =~ "noch nicht verfügbar"

      # inside the step-up window the domain is asked (and its stub refuses)
      {stepped, _} = open(build_conn(), tenant, admin, "/settings/sales", step_up: true)
      html = render_hook(stepped, "purge", %{"source_id" => "x"})
      assert html =~ "Datenquelle nicht gefunden"
    end

    test "the destructive buttons carry a confirmation and the step-up fields", %{
      conn: conn,
      tenant: tenant,
      admin: admin
    } do
      html = render_component(&SettingsSales.source_panel/1, panel_assigns(tenant, admin))

      assert html =~ "Gefahrenbereich"
      assert html =~ "stepUpPassword"
      assert html =~ ~s(data-confirm="Die Quelle „Apple DE“ und alle importierten Daten endgültig löschen?")
      assert html =~ "Alle Daten löschen"
      _ = conn
    end
  end

  describe "source panel" do
    test "capabilities per report type, freshness, errors and no secrets", %{tenant: tenant, admin: admin} do
      html = render_component(&SettingsSales.source_panel/1, panel_assigns(tenant, admin))

      assert html =~ "Apple DE"
      assert html =~ "88123456"
      assert html =~ "Braucht Aufmerksamkeit"
      assert html =~ "Erlaubt"
      assert html =~ "Nicht erlaubt"
      assert html =~ "Nicht geprüft"
      assert html =~ "Braucht die Rolle Finanzen, Admin oder Account Holder."
      assert html =~ "Lesen braucht Vertrieb, Finanzen oder Admin; Berichtsanfragen anlegen braucht Admin."
      assert html =~ "2 Berichtstage im Rückstand"
      assert html =~ "Letzten Fehler anzeigen"
      assert html =~ "Zugriff auf Finanzberichte verweigert"
      assert html =~ "Analytics-Berichte anfordern"
      assert html =~ ~s(name="source_id")
      refute html =~ "PRIVATE KEY"
    end
  end

  describe "analytics requests" do
    test "the panel names apps without a request and offers the one-off admin key", %{tenant: tenant, admin: admin} do
      assigns = panel_assigns(tenant, admin)

      apps = [
        %{id: "a1", name: "Pulse", apple_id: "1", state: "active"},
        %{id: "a2", name: "Zeta", apple_id: "2", state: "needs_admin"},
        %{id: "a3", name: "Neu", apple_id: "3", state: "pending"}
      ]

      html =
        render_component(
          &SettingsSales.source_panel/1,
          Keyword.update!(assigns, :status, &Map.put(&1, :analytics_apps, apps))
        )

      assert html =~ "Wird beim nächsten Import automatisch angefragt: Neu"
      assert html =~ "Noch keine Analytics-Anfrage, weil der gespeicherte Schlüssel sie nicht anlegen darf"
      assert html =~ "(Admin-Rolle nötig): Zeta."
      refute html =~ "Pulse."
      assert html =~ "Anfragen mit einmaligem Admin-Schlüssel anlegen"
      assert html =~ ~s(id="admin-key-s1" open)
      assert html =~ ~s(name="private_key")

      quiet = render_component(&SettingsSales.source_panel/1, assigns)
      refute quiet =~ "data-analytics-needs-admin"
      refute quiet =~ ~s(id="admin-key-s1" open)
    end

    test "submitting a one-off admin key creates the requests and never shows the key again", %{
      conn: conn,
      tenant: tenant,
      admin: admin
    } do
      %{source: source} = ReviewRelay.SalesAppleFixtures.setup_source(tenant, %{analytics_enabled: true})
      pem = ReviewRelay.ReviewsFixtures.ec_private_key_pem()

      ReviewRelay.SalesAppleFixtures.stub_apple(fn
        %{method: "GET", path: "/v1/apps/" <> _} -> {:json, 200, %{data: []}}
        %{method: "POST"} -> {:json, 201, %{data: %{id: "req-1", attributes: %{accessType: "ONGOING"}}}}
        _ -> {:status, 404}
      end)

      {view, _} = open(conn, tenant, admin)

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
      assert [%{method: "POST"}] = Enum.filter(ReviewRelay.SalesAppleFixtures.requests(), &(&1.method == "POST"))
    end

    test "an invalid one-off key is a friendly error", %{conn: conn, tenant: tenant, admin: admin} do
      %{source: source} = ReviewRelay.SalesAppleFixtures.setup_source(tenant, %{analytics_enabled: true})
      {view, _} = open(conn, tenant, admin)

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

      {view, html} = open(conn, tenant, admin)
      assert html =~ "Außer Admins hat niemand Finanzzugriff."
      assert has_element?(view, "#grant-access select option", person.display_name)
      refute has_element?(view, "#grant-access select option", admin.display_name)

      # no step-up: refused
      view |> form("#grant-access", %{"user_id" => person.id}) |> render_submit()
      assert {:ok, []} = Access.list_grants(actor)
      refute Access.granted?(tenant.id, person.id)

      # inside the step-up window
      {stepped, _} = open(build_conn(), tenant, admin, "/settings/sales", step_up: true)
      html = stepped |> form("#grant-access", %{"user_id" => person.id}) |> render_submit()

      assert html =~ "Finanzzugriff erteilt."
      assert Access.granted?(tenant.id, person.id)
      assert has_element?(stepped, ~s(ul[aria-label="Personen mit Finanzzugriff"] li), person.display_name)
      refute has_element?(stepped, "#grant-access select option", person.display_name)

      html = stepped |> form("#revoke-#{person.id}") |> render_submit()
      assert html =~ "Finanzzugriff entzogen."
      refute Access.granted?(tenant.id, person.id)
    end

    test "choosing nobody is a friendly error", %{conn: conn, tenant: tenant, admin: admin} do
      {view, _} = open(conn, tenant, admin, "/settings/sales", step_up: true)
      html = view |> form("#grant-access", %{"user_id" => ""}) |> render_submit()
      assert html =~ "Wähle zuerst eine Person."
    end

    test "grants of the other tenant are not listed", %{conn: conn, tenant: tenant, admin: admin} do
      other = TestTenants.b()
      stranger = user_with_role(other, "editor")
      grant_financial_fixture(other, stranger)

      {_view, html} = open(conn, tenant, admin)
      refute html =~ stranger.display_name
    end
  end

  describe "alert rules" do
    test "page, validation of the rule form and the domain's answer", %{conn: conn, tenant: tenant, admin: admin} do
      {view, html} = open(conn, tenant, admin, "/settings/sales/alerts")

      assert html =~ "Warnregeln"
      assert html =~ "So funktionieren Warnungen"
      assert has_element?(view, "#add-rule")
      assert has_element?(view, ~s(.pageBack[href="/settings/sales"]))

      bad = view |> form("#add-rule", %{"threshold_pct" => "abc"}) |> render_submit()
      assert bad =~ "Der Schwellenwert muss eine Zahl zwischen 1 und 1000 Prozent sein."

      bad = view |> form("#add-rule", %{"cooldown_hours" => "-3"}) |> render_submit()
      assert bad =~ "Der Cooldown muss eine ganze Zahl von Stunden zwischen 0 und 720 sein."

      ok = view |> form("#add-rule", %{"kind" => "download_change", "threshold_pct" => "25"}) |> render_submit()
      assert ok =~ "Warnregel gespeichert." or ok =~ "noch nicht verfügbar"
    end
  end

  # ---------------------------------------------------------------------------------------------- helpers

  defp panel_assigns(_tenant, _admin) do
    source = %{
      id: "s1",
      store: "apple",
      name: "Apple DE",
      connection_id: "c1",
      vendor_number: "88123456",
      enabled: true,
      sales_enabled: true,
      subscriptions_enabled: true,
      finance_enabled: true,
      analytics_enabled: true,
      demo: false,
      status: "attention",
      capabilities: %{
        "sales" => "ok",
        "subscriptions" => "ok",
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
      connection_name: "ASC",
      report_types: ~w(sales subscriptions finance analytics),
      locale: "de",
      today: ~D[2026-11-04],
      step_up_active: false,
      current_actor: %ReviewRelay.Actor{kind: :user, role: "admin", user: %{email: "admin@example.test"}}
    ]
  end
end
