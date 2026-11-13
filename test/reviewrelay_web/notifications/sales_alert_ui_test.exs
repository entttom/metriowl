defmodule ReviewRelayWeb.NotificationsLive.SalesAlertUITest do
  @moduledoc """
  The new `sales_alert` event type in the notification UI: preference matrix, inbox, e-mail and push/Telegram links,
  and the audit labels of the sales and ASO events (notifications area).
  """
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.Fixtures.Notifications
  import ReviewRelay.Fixtures.NotificationsWeb

  alias ReviewRelay.Auth.EventLabels
  alias ReviewRelay.Notifications.{EmailDelivery, Preferences, SalesLink}
  alias ReviewRelayWeb.AuditLabels

  setup %{conn: conn} do
    fake_step_up()
    tenant = TestTenants.a()
    user = user_fixture(tenant)
    %{conn: log_in_user(conn, tenant, user), tenant: tenant, user: user}
  end

  describe "preference matrix" do
    test "has the Umsatz-Hinweis row with four cells; inbox and email on by default, push and Telegram off",
         %{conn: conn, tenant: tenant, user: user} do
      assert Preferences.matrix(tenant.id, user.id)["sales_alert:web"]

      {:ok, view, html} = live(conn, "/notification-settings")
      assert html =~ "Umsatz-Hinweis"
      assert length(Regex.scan(~r/name="matrix_sales_alert_/, html)) == 4

      for channel <- ["web", "email"] do
        assert has_element?(view, ~s(input[name="matrix_sales_alert_#{channel}"][checked]))
      end

      for channel <- ["push", "telegram"] do
        refute has_element?(view, ~s(input[name="matrix_sales_alert_#{channel}"][checked]))
      end
    end

    test "saving keeps the row enabled and stores a switched-off cell", %{conn: conn, tenant: tenant, user: user} do
      {:ok, view, _html} = live(conn, "/notification-settings")

      render_submit(view, "save", settings_params(user))
      matrix = Preferences.matrix(tenant.id, user.id)
      assert Enum.all?(Preferences.channels(), &matrix["sales_alert:#{&1}"])

      {:ok, view, _html} = live(conn, "/notification-settings")
      render_submit(view, "save", user |> settings_params() |> Map.delete("matrix_sales_alert_email"))
      matrix = Preferences.matrix(tenant.id, user.id)
      refute matrix["sales_alert:email"]
      assert matrix["sales_alert:web"] and matrix["sales_alert:push"] and matrix["trend_alert:email"]
    end
  end

  describe "inbox" do
    test "shows the type label and a button to the linked sales page instead of the path line", ctx do
      path = "/sales/reports/abc-123"

      notification_fixture(ctx.tenant, ctx.user, %{
        type: "sales_alert",
        title: "Wochenbericht: Pulse",
        body: SalesLink.append("Downloads: 12.345", path)
      })

      notification_fixture(ctx.tenant, ctx.user, %{type: "sales_alert", title: "Ohne Link", body: "Nur Text"})

      {:ok, view, html} = live(ctx.conn, "/notifications")
      assert html =~ "Umsatz-Hinweis"
      assert html =~ "Downloads: 12.345"
      refute has_element?(view, ".ixRowText", path)
      assert has_element?(view, ~s(a[href="#{path}"]), "Verkäufe öffnen")
      assert has_element?(view, ~s(a[href="#{path}"]), "Wochenbericht: Pulse")
      assert html =~ "Ohne Link"
    end
  end

  describe "links in mail and push" do
    test "e-mail and digest replace the path line by an absolute link", ctx do
      smtp_fixture(ctx.tenant, %{base_url: "https://reviews.example.com/"})
      fake_smtp()
      mailed = user_fixture(ctx.tenant, %{email: "m#{unique()}@example.test"})
      preferences_fixture(ctx.tenant, mailed, %{email_enabled: true})

      notification_fixture(ctx.tenant, mailed, %{
        type: "sales_alert",
        title: "Downloads gesunken: Pulse",
        body: SalesLink.append("70 statt 120", "/sales/insights"),
        email_status: "pending"
      })

      assert %{sent: 1} = EmailDelivery.process_pending(ctx.tenant.id)
      assert_receive {:smtp, :deliver, email, _config}
      assert email.text_body =~ "70 statt 120"
      assert email.text_body =~ "In ReviewRelay öffnen: https://reviews.example.com/sales/insights"
      refute email.text_body =~ "70 statt 120\n/sales/insights"
      assert email.html_body =~ ~s(href="https://reviews.example.com/sales/insights")

      digest = user_fixture(ctx.tenant, %{email: "d#{unique()}@example.test"})

      preferences_fixture(ctx.tenant, digest, %{
        email_enabled: true,
        email_digest_enabled: true,
        digest_hour: 0,
        timezone: "Etc/UTC"
      })

      notification_fixture(ctx.tenant, digest, %{
        type: "sales_alert",
        title: "Wochenbericht: Pulse",
        body: SalesLink.append("Downloads: 5", "/sales/reports/r1"),
        email_status: "digest_pending"
      })

      assert %{sent: 1} = EmailDelivery.process_digests(ctx.tenant.id)
      assert_receive {:smtp, :deliver, digest_mail, _config}
      assert digest_mail.text_body =~ "Wochenbericht: Pulse"
      assert digest_mail.text_body =~ "https://reviews.example.com/sales/reports/r1"
      assert digest_mail.html_body =~ "In ReviewRelay öffnen"
      refute digest_mail.text_body =~ "Downloads: 5\n  /sales/reports/r1"
    end

    test "SalesLink only splits sales alerts and only known in-app paths" do
      assert SalesLink.split("sales_alert", "Text\n/sales/reports/x1") == {"Text", "/sales/reports/x1"}
      assert SalesLink.split("sales_alert", "Text\n/settings/sales") == {"Text", "/settings/sales"}
      assert SalesLink.split("sales_alert", "Text\n/reviews/9") == {"Text\n/reviews/9", nil}

      assert SalesLink.split("sales_alert", "Text\nhttps://evil.example/sales") ==
               {"Text\nhttps://evil.example/sales", nil}

      assert SalesLink.split("sales_alert", "//evil.example\n//sales/x") == {"//evil.example\n//sales/x", nil}
      assert SalesLink.split("assigned", "Text\n/sales/insights") == {"Text\n/sales/insights", nil}
      assert SalesLink.append("Body", "https://evil.example") == "Body"
      assert SalesLink.append("Body", nil) == "Body"
    end
  end

  describe "audit labels" do
    @events ~w(sales.financial_access_granted sales.financial_access_revoked sales.alert_rule_saved sales.report_delivered
               sales.alert_notified sales.alert_summarized sales.alert_unaddressed sales.source_connected sales.source_updated
               sales.source_disconnected sales.source_purged sales.source_access_checked sales.source_resync_requested
               sales.source_analytics_requested sales.exported aso.listing_saved aso.suggestion_decided)

    test "every sales and ASO audit event has a German and an English label" do
      for event <- @events, module <- [EventLabels, AuditLabels] do
        de = module.event_label(event, "de")
        en = module.event_label(event, "en")
        refute de == en, "#{inspect(module)} #{event} has the same label in both languages: #{de}"
        refute de =~ " · ", "#{inspect(module)} #{event} fell back to the generic label: #{de}"
        refute en =~ " · ", "#{inspect(module)} #{event} fell back to the generic label: #{en}"
      end
    end

    test "every sales/ASO audit event the code writes has a label (scanned from lib/)" do
      emitted =
        "lib/**/*.ex"
        |> Path.wildcard()
        |> Enum.reject(&String.ends_with?(&1, ["event_labels.ex", "audit_labels.ex"]))
        |> Enum.flat_map(&Regex.scan(~r/"((?:sales|aso)\.[a-z_]+)"/, File.read!(&1), capture: :all_but_first))
        |> List.flatten()
        |> Enum.uniq()

      assert "sales.access_checked" in emitted

      for event <- emitted, module <- [EventLabels, AuditLabels] do
        refute module.event_label(event, "en") =~ " · ", "#{inspect(module)} has no label for #{event}"
      end
    end

    test "specific labels" do
      assert AuditLabels.event_label("sales.alert_rule_saved", "de") == "Umsatz-Alarmregel gespeichert"
      assert EventLabels.event_label("sales.report_delivered", "en") == "Sales report announced"
      assert AuditLabels.event_label("sales.financial_access_granted", "de") == "Zugriff auf Finanzdaten erteilt"
      assert AuditLabels.entity_label("sales_report", "de") == "Verkaufsbericht"
      assert EventLabels.entity_label("sales_source", "en") == "Sales data source"
    end

    test "sales events are filed under the intelligence category" do
      assert EventLabels.category("sales.alert_rule_saved") == "intelligence"
      assert AuditLabels.event_category("aso.listing_saved") == "intelligence"
    end
  end
end
