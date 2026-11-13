defmodule ReviewRelayWeb.NotificationsLive.NoiseTest do
  @moduledoc """
  Settings and inbox for less notification noise (docs/NOTIFICATIONS_CONCEPT.md): presets, the matrix grouped by
  urgency class, report toggles, muted apps (only own tenant's accessible apps), the push star threshold, and the
  inbox filter by class with "mark these as read".
  """
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.Fixtures.Notifications
  import ReviewRelay.Fixtures.NotificationsWeb
  require Ash.Query

  alias ReviewRelay.Notifications.{Notification, PersonalSettings, Preferences, SalesLink}

  setup %{conn: conn} do
    fake_step_up()
    tenant = TestTenants.a()
    user = user_fixture(tenant)
    %{conn: log_in_user(conn, tenant, user), tenant: tenant, user: user}
  end

  describe "settings" do
    test "shows presets, the matrix grouped by class, reports and the apps to mute", %{conn: conn, tenant: tenant} do
      app = app_fixture(tenant, %{name: "Mutable App"})
      {:ok, view, html} = live(conn, "/notification-settings")

      assert has_element?(view, ~s(#preset button[aria-pressed="true"]), "Ausgewogen")
      assert html =~ "Nur Wichtiges"

      for title <- ["Handeln", "Hinweise", "Berichte"],
          do: assert(has_element?(view, ".ixMatrixGroup th", title))

      assert has_element?(view, ~s(input[name="matrix_report_web"][checked]))
      refute has_element?(view, ~s(input[name="matrix_report_push"][checked]))
      assert has_element?(view, ~s(input[name="reportWeeklyEnabled"][checked]))
      assert has_element?(view, ~s(input[name="mutedApps[]"][value="#{app.id}"]))
      assert has_element?(view, ~s(select[name="newReviewPushMaxRating"] option[value="2"][selected]))
    end

    test "choosing a preset saves the matrix right away", %{conn: conn, tenant: tenant, user: user} do
      {:ok, view, _html} = live(conn, "/notification-settings")

      assert {:error, {:live_redirect, %{to: "/notification-settings"}}} =
               view |> element(~s(#preset button[phx-value-preset="essential"])) |> render_click()

      assert Preferences.matching_preset(Preferences.matrix(tenant.id, user.id)) == "essential"

      assert [_] =
               ReviewRelay.Accounts.AuditLog
               |> Ash.Query.filter(event == "notifications.preset_applied")
               |> Ash.read!(ReviewRelay.Tenancy.system_opts(tenant.id))

      {:ok, view, _html} = live(conn, "/notification-settings")
      assert has_element?(view, ~s(#preset button[aria-pressed="true"]), "Nur Wichtiges")
    end

    test "unknown presets are refused" do
      tenant = TestTenants.a()
      user = user_fixture(tenant)

      assert {:error, %{de: "Unbekannte Voreinstellung."}, nil} =
               PersonalSettings.apply_preset(actor(tenant, user), "loud")
    end
  end

  describe "saving" do
    test "stores report toggles, the push threshold and muted apps of the own tenant only", %{
      tenant: tenant,
      user: user
    } do
      app = app_fixture(tenant)
      foreign = app_fixture(TestTenants.b())

      params =
        settings_params(user, %{
          "newReviewPushMaxRating" => "3",
          "reportsPresent" => "1",
          "reportWeeklyEnabled" => "1",
          "mutedAppsPresent" => "1",
          "mutedApps" => [app.id, foreign.id, "nope"]
        })

      assert {:ok, _, _} = PersonalSettings.save(actor(tenant, user), params, "127.0.0.1")
      prefs = Preferences.for_user(tenant.id, user.id)

      assert prefs.new_review_push_max_rating == 3
      assert prefs.report_weekly_enabled
      refute prefs.report_brief_enabled
      refute prefs.report_sales_enabled
      assert Preferences.muted_app_ids(prefs) == [app.id]
    end

    test "forms without the report and mute sections keep the stored values", %{tenant: tenant, user: user} do
      app = app_fixture(tenant)

      preferences_fixture(tenant, user, %{
        report_brief_enabled: false,
        muted_app_ids_json: Jason.encode!([app.id])
      })

      assert {:ok, _, _} = PersonalSettings.save(actor(tenant, user), settings_params(user), "127.0.0.1")
      prefs = Preferences.for_user(tenant.id, user.id)
      refute prefs.report_brief_enabled
      assert prefs.report_weekly_enabled
      assert Preferences.muted_app_ids(prefs) == [app.id]
    end

    test "rejects an invalid push star threshold", %{tenant: tenant, user: user} do
      params = settings_params(user, %{"newReviewPushMaxRating" => "6"})

      assert {:error, %{de: "Die Sterne-Grenze für Push ist ungültig."}, nil} =
               PersonalSettings.save(actor(tenant, user), params, "127.0.0.1")
    end
  end

  describe "inbox" do
    setup %{tenant: tenant, user: user} do
      report =
        notification_fixture(tenant, user, %{
          type: "report",
          title: "Wochenbericht KW 45 · 2 Apps mit Aktivität",
          body: SalesLink.append("Busy App: 12 Reviews", "/analytics?tab=reports")
        })

      source =
        notification_fixture(tenant, user, %{
          type: "source_error",
          title: "Verkaufsdaten-Abruf gestört: Alle Apps",
          body: SalesLink.append("Betroffener Zeitraum: 13.11.2026", "/stores")
        })

      hint = notification_fixture(tenant, user, %{type: "trend_alert", title: "Trend: Login"})
      %{report: report, source: source, hint: hint}
    end

    test "filters by class and labels reports and failing imports", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/notifications")
      assert html =~ "Wochenbericht KW 45"
      assert html =~ "Trend: Login"

      {:ok, view, _html} = live(conn, "/notifications?class=report")
      assert has_element?(view, ".ixRow", "Wochenbericht KW 45")
      refute has_element?(view, ".ixRow", "Trend: Login")
      assert has_element?(view, ".ixRow .badge", "Bericht")
      assert has_element?(view, ~s(a[href="/analytics?tab=reports"]), "Bericht öffnen")
      refute has_element?(view, ".ixRowText", "/analytics")

      {:ok, view, _html} = live(conn, "/notifications?class=action")
      assert has_element?(view, ".ixRow .badge.bad", "Datenabruf gestört")
      assert has_element?(view, ~s(a[href="/stores"]), "Store-Konten öffnen")
      refute has_element?(view, ".ixRow", "Wochenbericht")
    end

    test "\"mark these as read\" only touches the filtered class", ctx do
      {:ok, view, _html} = live(ctx.conn, "/notifications?class=report")
      view |> element("button", "Diese als gelesen markieren") |> render_click()

      read = fn row ->
        Ash.get!(Notification, row.id, ReviewRelay.Tenancy.system_opts(ctx.tenant.id)).read_at
      end

      assert read.(ctx.report)
      refute read.(ctx.hint)
      refute read.(ctx.source)
    end
  end
end
