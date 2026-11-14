defmodule ReviewRelayWeb.NotificationsAdminPagesTest do
  # Ports of src/app/settings/delivery/page.tsx (+ smtp, test-email, web-push routes), src/app/telegram/page.tsx
  # (+ telegram bot/target routes) and src/app/approvals/page.tsx.
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.Fixtures.Notifications
  import ReviewRelay.Fixtures.NotificationsTelegram
  alias ReviewRelay.Notifications.{Data, Mailer, PushSubscription, WebPush}

  setup %{conn: conn} do
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    %{conn: conn |> log_in_user(tenant, admin) |> with_step_up(), tenant: tenant, admin: admin}
  end

  describe "delivery settings" do
    test "editors are redirected away (admin-only page)", %{tenant: tenant} do
      editor = user_fixture(tenant, %{role: "editor"})
      conn = log_in_user(build_conn(), tenant, editor)
      assert {:error, {:redirect, %{to: "/"}}} = live(conn, "/settings/delivery")
      assert {:error, {:redirect, %{to: "/"}}} = live(conn, "/settings/delivery/email")
      assert {:error, {:redirect, %{to: "/"}}} = live(conn, "/settings/delivery/push")
      assert {:error, {:redirect, %{to: "/"}}} = live(conn, "/telegram")
      assert {:error, {:redirect, %{to: "/"}}} = live(conn, "/approvals")
    end

    test "the overview links each channel forward, each channel page links back", %{conn: conn} do
      {:ok, view, html} = live(conn, "/settings/delivery")
      refute html =~ "uiSection"
      refute has_element?(view, "#smtp-form")
      assert has_element?(view, ~s(a#channel-email[href="/settings/delivery/email"][data-nav-transition="forward"]))
      assert has_element?(view, ~s(a#channel-push[href="/settings/delivery/push"][data-nav-transition="forward"]))
      assert has_element?(view, "#channel-email", "Noch kein SMTP-Server eingerichtet.")
      assert has_element?(view, "#channel-push", "Noch keine VAPID-Schlüssel erzeugt.")

      for path <- ["/settings/delivery/email", "/settings/delivery/push"] do
        {:ok, view, html} = live(conn, path)
        assert has_element?(view, ~s(a.pageBack[href="/settings/delivery"][data-nav-transition="back"]))
        refute html =~ "uiSection"
      end

      {:ok, view, _html} = live(conn, "/settings/delivery/email")
      assert has_element?(view, "#smtp-form .admSaveBar button[type=submit]")
      assert has_element?(view, "#test-email-form")
    end

    test "a tenant-B admin's SMTP save does not touch tenant A", %{tenant: tenant} do
      other = TestTenants.b()
      conn = build_conn() |> log_in_user(other, TestTenants.admin(other)) |> with_step_up()
      {:ok, view, _html} = live(conn, "/settings/delivery/email")

      params = %{
        "enabled" => "1",
        "host" => "smtp.example.com",
        "port" => "587",
        "fromName" => "B",
        "fromEmail" => "b@example.com"
      }

      assert {:error, {:live_redirect, %{to: "/settings/delivery/email"}}} =
               view |> form("#smtp-form", params) |> render_submit()

      assert %{host: "smtp.example.com"} = Mailer.settings(other.id)
      assert Mailer.settings(tenant.id) == nil
    end

    test "SMTP save: host SSRF guard, port guard and success", %{conn: conn, tenant: tenant} do
      {:ok, _view, html} = live(conn, "/settings/delivery")
      assert html =~ "E-Mail-Versand (SMTP)"
      assert html =~ "Nicht eingerichtet"
      {:ok, view, _html} = live(conn, "/settings/delivery/email")

      params = %{
        "enabled" => "1",
        "host" => "127.0.0.1",
        "port" => "587",
        "fromName" => "Team",
        "fromEmail" => "noreply@example.com"
      }

      assert render_submit(view, "save_smtp", params) =~ "privates oder reserviertes Ziel"

      assert render_submit(view, "save_smtp", %{params | "host" => "smtp.example.com", "port" => "26"}) =~
               "nicht freigegeben"

      # saving stays on the subpage
      assert {:error, {:live_redirect, %{to: "/settings/delivery/email"}}} =
               view |> form("#smtp-form", %{params | "host" => "smtp.example.com"}) |> render_submit()

      assert %{enabled: true, host: "smtp.example.com"} = Mailer.settings(tenant.id)

      {:ok, view, _html} = live(conn, "/settings/delivery")
      assert has_element?(view, "#channel-email", "smtp.example.com:587 · noreply@example.com")
      assert has_element?(view, "#channel-email", "Aktiv")
    end

    test "test email goes through the configured SMTP client", %{conn: conn, tenant: tenant} do
      fake_smtp()
      smtp_fixture(tenant)
      {:ok, view, _html} = live(conn, "/settings/delivery/email")

      assert view |> form("#test-email-form", %{"to" => "ops@example.com"}) |> render_submit() =~
               "Test-E-Mail wurde an ops@example.com gesendet."

      assert_received {:smtp, :deliver, _email, _config}
    end

    test "VAPID generate enables push; regenerating wipes subscriptions; toggle", %{conn: conn, tenant: tenant} do
      {:ok, view, _html} = live(conn, "/settings/delivery/push")
      assert render_submit(view, "toggle_push", %{"enabled" => "1"}) =~ "Web Push ist noch nicht eingerichtet."
      assert render_submit(view, "generate_vapid", %{"subject" => ""}) =~ "Bitte einen VAPID-Kontakt angeben."

      assert {:error, {:live_redirect, %{to: "/settings/delivery/push"}}} =
               view |> form("#push-generate-form", %{"subject" => "mailto:ops@example.com"}) |> render_submit()

      assert %{enabled: true} = first = WebPush.settings(tenant.id)

      user = user_fixture(tenant)

      create!(tenant, PushSubscription, %{
        user_id: user.id,
        endpoint: "https://push.example.com/abc",
        p256dh: String.duplicate("a", 87),
        auth: String.duplicate("b", 22)
      })

      {:ok, view, _html} = live(conn, "/settings/delivery")
      assert has_element?(view, "#channel-push", "1 registrierter Browser · mailto:ops@example.com")

      {:ok, view, html} = live(conn, "/settings/delivery/push")
      assert html =~ "1 registrierter Browser"
      assert has_element?(view, ~s(#push-device-link[href="/notification-settings#push-device"]))

      assert {:error, {:live_redirect, _}} =
               render_submit(view, "generate_vapid", %{"subject" => "https://example.com"})

      refute WebPush.settings(tenant.id).public_key == first.public_key
      assert Ash.read!(PushSubscription, ReviewRelay.Tenancy.system_opts(tenant.id)) == []

      {:ok, view, _html} = live(conn, "/settings/delivery/push")
      assert {:error, {:live_redirect, _}} = render_submit(view, "toggle_push", %{})
      assert %{enabled: false} = WebPush.settings(tenant.id)

      {:ok, view, _html} = live(conn, "/settings/delivery/push")
      refute has_element?(view, "#push-device-link")
    end
  end

  describe "telegram page" do
    test "bot create with getMe, invalid token format and target create", %{conn: conn, tenant: tenant} do
      stub_telegram()
      {:ok, view, html} = live(conn, "/telegram")
      assert html =~ "Noch kein Bot"

      assert render_submit(view, "create_bot", %{"name" => "Bot", "token" => "nope"}) =~
               "Der Telegram-Bot-Token hat kein gültiges Format."

      {:ok, view, html} =
        view |> render_submit("create_bot", %{"name" => "Bot", "token" => token()}) |> follow_redirect(conn)

      assert html =~ "erfolgreich verbunden"
      assert html =~ "@bot"
      [bot] = ReviewRelay.Telegram.Admin.bots(actor(tenant, TestTenants.admin(tenant)))

      assert {:error, {:live_redirect, _}} =
               render_submit(view, "create_target", %{"botId" => bot.id, "name" => "Team", "chatId" => "-1001"})

      {:ok, _view, html} = live(conn, "/telegram")
      assert html =~ "-1001"
      assert html =~ "Alle im Chat dürfen handeln"
    end

    test "deleting a bot with delivered reviews is refused", %{conn: conn, tenant: tenant} do
      bot = bot_fixture(tenant)
      target = target_fixture(tenant, bot)
      review = review_fixture(tenant, app_fixture(tenant))

      create!(tenant, ReviewRelay.Reviews.ReviewDelivery, %{
        review_id: review.id,
        target_id: target.id,
        telegram_message_id: "1",
        telegram_chat_id: target.chat_id
      })

      {:ok, view, html} = live(conn, "/telegram/bots/#{bot.id}")
      assert html =~ "Hat bereits 1 Review(s) zugestellt"
      refute has_element?(view, "#bot-delete-#{bot.id}")
      assert render_submit(view, "delete_bot", %{"botId" => bot.id}) =~ "kann nicht gelöscht werden"
      assert Data.get(ReviewRelay.Notifications.TelegramBot, tenant.id, bot.id)

      {:ok, view, html} = live(conn, "/telegram/targets/#{target.id}")
      assert html =~ "Hat bereits 1 Review(s) erhalten"
      refute has_element?(view, "#target-delete-#{target.id}")
    end

    test "bots and targets open on their own pages; saving stays there, deleting returns to the list",
         %{conn: conn, tenant: tenant} do
      stub_telegram()
      bot = bot_fixture(tenant, %{name: "Alpha Bot"})
      target = target_fixture(tenant, bot, %{name: "Support"})

      # The list opens each entry on its own page (slides in) instead of an inline form.
      {:ok, _view, html} = live(conn, "/telegram")
      assert html =~ ~r/<a[^>]*href="\/telegram\/bots\/#{bot.id}"[^>]*data-nav-transition="forward"/
      assert html =~ ~r/<a[^>]*href="\/telegram\/targets\/#{target.id}"[^>]*data-nav-transition="forward"/
      refute html =~ "bot-form-#{bot.id}"
      refute html =~ "target-form-#{target.id}"
      assert html =~ "bot-create-form"
      assert html =~ "target-create-form"

      # Bot page: back link to the list (slides back), saving stays on the page.
      {:ok, view, html} = live(conn, "/telegram/bots/#{bot.id}")
      assert html =~ ~r/<a[^>]*href="\/telegram"[^>]*data-nav-transition="back"/
      assert html =~ "Alpha Bot"

      html = view |> form("#bot-form-#{bot.id}", %{name: "Beta Bot", enabled: "1"}) |> render_submit()
      assert html =~ "Telegram-Bot „Beta Bot“ wurde gespeichert."
      assert html =~ ~s(id="bot-form-#{bot.id}")
      assert Data.get(ReviewRelay.Notifications.TelegramBot, tenant.id, bot.id).name == "Beta Bot"

      # Target page: saving stays, deleting returns to the list with the message.
      {:ok, view, html} = live(conn, "/telegram/targets/#{target.id}")
      assert html =~ ~r/<a[^>]*href="\/telegram"[^>]*data-nav-transition="back"/
      assert html =~ "Beta Bot"

      html =
        view
        |> form("#target-form-#{target.id}", %{name: "Support DE", chatId: "-1009", enabled: "1"})
        |> render_submit()

      assert html =~ "Telegram-Ziel „Support DE“ wurde gespeichert."
      assert html =~ ~s(id="target-form-#{target.id}")

      {:ok, _view, html} =
        view |> element("#target-delete-#{target.id}") |> render_submit() |> follow_redirect(conn, "/telegram")

      assert html =~ "Telegram-Ziel „Support DE“ wurde gelöscht."
      refute Data.get(ReviewRelay.Notifications.TelegramTarget, tenant.id, target.id)

      {:ok, view, _html} = live(conn, "/telegram/bots/#{bot.id}")

      {:ok, _view, html} =
        view |> element("#bot-delete-#{bot.id}") |> render_submit() |> follow_redirect(conn, "/telegram")

      assert html =~ "Telegram-Bot „Beta Bot“ wurde gelöscht."
      assert html =~ "Noch kein Bot"
    end

    test "the target page sends a test message and stays there", %{conn: conn, tenant: tenant} do
      stub_telegram()
      bot = bot_fixture(tenant)
      target = target_fixture(tenant, bot, %{name: "Support", chat_id: "-1001"})

      {:ok, view, _html} = live(conn, "/telegram/targets/#{target.id}")
      assert has_element?(view, "#target-test-#{target.id} button:not([disabled])", "Testnachricht senden")

      html = view |> element("#target-test-#{target.id}") |> render_submit()
      assert html =~ "Testnachricht an „Support“ wurde gesendet."
      assert html =~ ~s(id="target-form-#{target.id}")

      assert_received {:telegram, "sendMessage",
                       %{"chat_id" => "-1001", "text" => "<b>✅ ReviewRelay-Testnachricht</b>" <> _}}

      disabled = target_fixture(tenant, bot, %{name: "Aus", enabled: false})
      {:ok, view, html} = live(conn, "/telegram/targets/#{disabled.id}")
      assert has_element?(view, "#target-test-#{disabled.id} button[disabled]")
      assert html =~ "Das Ziel ist deaktiviert."
    end

    test "bot and target pages of another tenant or with unknown ids are not found", %{conn: conn} do
      other = TestTenants.b()
      foreign_bot = bot_fixture(other)
      foreign_target = target_fixture(other, foreign_bot)

      for path <- [
            "/telegram/bots/#{foreign_bot.id}",
            "/telegram/targets/#{foreign_target.id}",
            "/telegram/bots/#{Ecto.UUID.generate()}",
            "/telegram/targets/unknown"
          ] do
        assert_raise ReviewRelayWeb.NotificationsLive.NotFoundError, fn -> live(conn, path) end
      end
    end

    test "editors are redirected away from bot and target pages", %{tenant: tenant} do
      bot = bot_fixture(tenant)
      target = target_fixture(tenant, bot)
      conn = log_in_user(build_conn(), tenant, user_fixture(tenant, %{role: "editor"}))
      assert {:error, {:redirect, %{to: "/"}}} = live(conn, "/telegram/bots/#{bot.id}")
      assert {:error, {:redirect, %{to: "/"}}} = live(conn, "/telegram/targets/#{target.id}")
    end
  end

  describe "approvals" do
    setup %{tenant: tenant} do
      fake_contracts()
      app = app_fixture(tenant, %{name: "Approval App"})
      review = review_fixture(tenant, app, %{status: "awaiting_approval", body: "Original text"})
      editor = user_fixture(tenant, %{role: "editor", display_name: "Eddie Editor"})

      draft =
        create!(tenant, ReviewRelay.Reviews.ReviewDraft, %{
          review_id: review.id,
          body: "Proposed answer",
          status: "awaiting_approval",
          version_number: 2,
          approval_requested_by_user_id: editor.id,
          approval_requested_at: DateTime.utc_now()
        })

      %{review: review, draft: draft}
    end

    test "lists drafts awaiting approval next to the review", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/approvals")
      assert html =~ "Approval App"
      assert html =~ "Original text"
      assert html =~ "Proposed answer"
      assert html =~ "Eddie Editor"
      assert html =~ "1 warten auf dich"
    end

    test "approve publishes exactly this draft (with the shown edit version) and shows the feedback on the review",
         %{conn: conn, review: review, draft: draft} do
      {:ok, view, _html} = live(conn, "/approvals")

      {:ok, _review_view, html} =
        view |> render_click("approve", %{"draft_id" => draft.id}) |> follow_redirect(conn, "/reviews/#{review.id}")

      assert_received {:publish, %ReviewRelay.Actor{}, review_id, draft_id, opts}
      assert review_id == review.id
      assert draft_id == draft.id
      assert opts[:source] == "web"
      assert opts[:edit_version] == review.edit_version
      assert html =~ "Antwort Version 2 wurde veröffentlicht."
    end

    test "a quality gate warning or block opens the quality-gate page (TS actionNavigate)",
         %{conn: conn, review: review, draft: draft} do
      fake_contracts(%{publish_feedback: {:quality_gate, %{status: "warning"}}})
      {:ok, view, _html} = live(conn, "/approvals")

      assert {:error, {:live_redirect, %{to: to}}} = render_click(view, "approve", %{"draft_id" => draft.id})
      assert to == "/reviews/#{review.id}/quality-gate?draftId=#{draft.id}"
    end

    test "a stale edit version (409) is reported on the review page", %{conn: conn, review: review, draft: draft} do
      fake_contracts(%{
        publish_feedback:
          ReviewRelay.Reviews.Feedback.error(
            {"Der Review wurde inzwischen geändert.", "The review has been changed in the meantime."},
            status: 409
          )
      })

      {:ok, view, _html} = live(conn, "/approvals")

      {:ok, _review_view, html} =
        view |> render_click("approve", %{"draft_id" => draft.id}) |> follow_redirect(conn, "/reviews/#{review.id}")

      assert html =~ "inzwischen geändert"
    end

    test "an empty queue shows the empty state" do
      tenant = TestTenants.b()
      conn = log_in_user(build_conn(), tenant, TestTenants.admin(tenant))
      {:ok, _view, html} = live(conn, "/approvals")
      assert html =~ "Keine offenen Freigaben"
      refute html =~ "Approval App"
    end
  end
end
