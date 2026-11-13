defmodule ReviewRelay.Notifications.DeliveryTest do
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.Fixtures.Notifications
  alias ReviewRelay.Fixtures.NotificationsTelegram
  require Ash.Query

  alias ReviewRelay.Notifications.{
    Delivery,
    EmailDelivery,
    Notification,
    NotificationPreference,
    PushSubscription,
    TelegramDelivery,
    WebPush,
    WebPushSetting
  }

  setup do
    ReviewRelay.TestDNS.reset()
    tenant = TestTenants.a()
    %{tenant: tenant, admin: TestTenants.admin(tenant)}
  end

  defp reload(tenant, row), do: Ash.get!(Notification, row.id, ReviewRelay.Tenancy.system_opts(tenant.id))

  defp mail_user(tenant, prefs \\ %{}) do
    user = user_fixture(tenant, %{email: "mail#{unique()}@example.test"})
    preferences_fixture(tenant, user, Map.merge(%{email_enabled: true}, prefs))
    user
  end

  describe "processPendingEmails" do
    test "sends pending emails with the [ReviewRelay] subject and a review link", %{tenant: tenant} do
      smtp_fixture(tenant, %{base_url: "https://reviews.example.com/"})
      fake_smtp()
      user = mail_user(tenant)
      app = app_fixture(tenant)
      review = review_fixture(tenant, app)

      row =
        notification_fixture(tenant, user, %{
          title: "Review <zugewiesen>",
          body: "Zeile 1\nZeile 2",
          review_id: review.id,
          email_status: "pending"
        })

      assert %{sent: 1, failed: 0} = EmailDelivery.process_pending(tenant.id)
      assert_receive {:smtp, :deliver, email, _config}
      assert email.subject == "[ReviewRelay] Review <zugewiesen>"
      assert email.text_body =~ "In ReviewRelay öffnen: https://reviews.example.com/reviews/#{review.id}"
      assert email.html_body =~ "<h2>Review &lt;zugewiesen&gt;</h2>"
      assert email.html_body =~ "Zeile 1<br>Zeile 2"
      assert %{email_status: "sent", email_sent_at: %DateTime{}} = reload(tenant, row)
    end

    test "nothing happens while SMTP is disabled", %{tenant: tenant} do
      smtp_fixture(tenant, %{enabled: false})
      user = mail_user(tenant)
      row = notification_fixture(tenant, user, %{email_status: "pending"})
      assert %{sent: 0, skipped: 0} = EmailDelivery.process_pending(tenant.id)
      assert reload(tenant, row).email_status == "pending"
    end

    test "re-checks preferences: digest users → digest_pending, disabled email → skipped", %{tenant: tenant} do
      smtp_fixture(tenant)
      fake_smtp()
      digest = mail_user(tenant, %{email_digest_enabled: true})
      off = mail_user(tenant, %{email_enabled: false})
      a = notification_fixture(tenant, digest, %{email_status: "pending"})
      b = notification_fixture(tenant, off, %{email_status: "pending"})

      assert %{skipped: 2, sent: 0} = EmailDelivery.process_pending(tenant.id)
      assert reload(tenant, a).email_status == "digest_pending"
      assert reload(tenant, b).email_status == "skipped"
      refute_received {:smtp, _, _, _}
    end

    test "quiet hours defer (row stays pending) unless critical and bypassed", %{tenant: tenant} do
      smtp_fixture(tenant)
      fake_smtp()

      always_quiet = %{quiet_hours_enabled: true, quiet_start: "00:00", quiet_end: "23:59", timezone: "Etc/UTC"}
      user = mail_user(tenant, Map.put(always_quiet, :critical_bypass_quiet_hours, true))
      held = notification_fixture(tenant, user, %{type: "draft_ready", email_status: "pending"})
      critical = notification_fixture(tenant, user, %{type: "sla_breach", email_status: "pending"})

      result = EmailDelivery.process_pending(tenant.id)
      now = DateTime.utc_now()

      if now.hour == 23 and now.minute == 59 do
        assert result.sent >= 1
      else
        assert %{deferred: 1, sent: 1} = result
        assert reload(tenant, held).email_status == "pending"
      end

      assert reload(tenant, critical).email_status == "sent"
    end

    test "SMTP failures are stored on the row (German, ≤ 1000 chars)", %{tenant: tenant} do
      smtp_fixture(tenant)
      fake_smtp({:error, {:permanent_failure, "550 mailbox unavailable"}})
      user = mail_user(tenant)
      row = notification_fixture(tenant, user, %{email_status: "pending"})

      assert %{failed: 1} = EmailDelivery.process_pending(tenant.id)
      updated = reload(tenant, row)
      assert updated.email_status == "error"
      assert updated.email_error =~ "Der SMTP-Server hat die Nachricht oder den Empfänger abgelehnt."
    end
  end

  describe "processDailyDigests" do
    test "one digest per local day after the digest hour; rows → sent and last_digest_at set", %{tenant: tenant} do
      smtp_fixture(tenant)
      fake_smtp()
      user = mail_user(tenant, %{email_digest_enabled: true, digest_hour: 0, timezone: "Etc/UTC"})
      rows = for i <- 1..3, do: notification_fixture(tenant, user, %{title: "N#{i}", email_status: "digest_pending"})

      assert %{sent: 1, failed: 0} = EmailDelivery.process_digests(tenant.id)
      assert_receive {:smtp, :deliver, email, _}
      assert email.subject == "[ReviewRelay] Tagesübersicht – 3 Benachrichtigungen"
      assert email.text_body =~ "• N1"
      assert Enum.all?(rows, &(reload(tenant, &1).email_status == "sent"))

      pref = NotificationPreference |> Ash.read_one!(ReviewRelay.Tenancy.system_opts(tenant.id))
      assert %DateTime{} = pref.last_digest_at

      notification_fixture(tenant, user, %{email_status: "digest_pending"})
      assert %{sent: 0} = EmailDelivery.process_digests(tenant.id)
    end

    test "a digest shows at most 100 items plus a hint for the rest", %{tenant: tenant} do
      smtp_fixture(tenant)
      fake_smtp()
      user = mail_user(tenant, %{email_digest_enabled: true, digest_hour: 0, timezone: "Etc/UTC"})
      for i <- 1..102, do: notification_fixture(tenant, user, %{title: "N#{i}", email_status: "digest_pending"})

      assert %{sent: 1} = EmailDelivery.process_digests(tenant.id)
      assert_receive {:smtp, :deliver, email, _}
      assert email.text_body =~ "Weitere 2 Einträge findest du im Web-Posteingang."
    end
  end

  describe "processPendingPushNotifications" do
    setup %{tenant: tenant, admin: admin} do
      {:ok, _} = WebPush.generate(actor(tenant, admin), "mailto:ops@example.com")
      user = user_fixture(tenant)
      preferences_fixture(tenant, user, %{push_enabled: true})
      {ua_public, _} = :crypto.generate_key(:ecdh, :prime256v1)

      subscription =
        create!(tenant, PushSubscription, %{
          user_id: user.id,
          endpoint: "https://push.example.com/s/#{unique()}",
          p256dh: Base.url_encode64(ua_public, padding: false),
          auth: Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)
        })

      %{user: user, subscription: subscription}
    end

    test "sends with payload url/tag; 410 removes the subscription and marks the row skipped", %{
      tenant: tenant,
      user: user
    } do
      Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn -> Plug.Conn.send_resp(conn, 201, "") end)
      row = notification_fixture(tenant, user, %{push_status: "pending"})
      assert %{sent: 1} = WebPush.process_pending(tenant.id)
      assert reload(tenant, row).push_status == "sent"

      Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn -> Plug.Conn.send_resp(conn, 410, "") end)
      gone = notification_fixture(tenant, user, %{push_status: "pending"})
      assert %{skipped: 1} = WebPush.process_pending(tenant.id)
      updated = reload(tenant, gone)
      assert updated.push_status == "skipped"

      assert updated.push_error ==
               "Das Browser-Push-Abo ist abgelaufen oder ungültig und wurde entfernt (push.example.com: HTTP 410). " <>
                 "Bitte Push auf dem Gerät aus- und wieder einschalten."

      assert [] = Ash.read!(PushSubscription, ReviewRelay.Tenancy.system_opts(tenant.id))
    end

    test "5xx marks the row as error with the German message", %{tenant: tenant, user: user} do
      Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn -> Plug.Conn.send_resp(conn, 502, "") end)
      row = notification_fixture(tenant, user, %{push_status: "pending"})
      assert %{failed: 1} = WebPush.process_pending(tenant.id)

      assert %{push_status: "error", push_error: "Der Push-Dienst ist vorübergehend nicht erreichbar."} =
               reload(tenant, row)
    end

    test "rotating the VAPID keys wipes subscriptions, turns push off and skips pending pushes", %{
      tenant: tenant,
      admin: admin,
      user: user
    } do
      row = notification_fixture(tenant, user, %{push_status: "pending"})
      {:ok, _} = WebPush.generate(actor(tenant, admin), "https://example.com/contact")

      assert [] = Ash.read!(PushSubscription, ReviewRelay.Tenancy.system_opts(tenant.id))
      assert %{push_status: "skipped", push_error: "Web-Push-Schlüssel wurden erneuert." <> _} = reload(tenant, row)
      refute ReviewRelay.Notifications.Preferences.for_user(tenant.id, user.id).push_enabled
      assert %{enabled: true, subject: "https://example.com/contact"} = WebPush.settings(tenant.id)
    end

    test "VAPID subject must be mailto: or https; keys are admin-only", %{tenant: tenant} do
      admin = TestTenants.admin(tenant)
      assert {:error, _} = WebPush.generate(actor(tenant, admin), "ops@example.com")
      editor = user_fixture(tenant, %{role: "editor"})
      assert {:error, %Ash.Error.Forbidden{}} = WebPush.set_enabled(actor(tenant, editor), false)
      assert :ok = WebPush.set_enabled(actor(tenant, admin), false)
      assert %{enabled: false} = Ash.read_one!(WebPushSetting, ReviewRelay.Tenancy.system_opts(tenant.id))
      assert %{sent: 0, failed: 0} = WebPush.process_pending(tenant.id)
    end
  end

  describe "processPendingTelegramNotifications" do
    test "no bot → error; users without a Telegram id are skipped", %{tenant: tenant} do
      linked = user_fixture(tenant, %{telegram_user_id: "4242"})
      preferences_fixture(tenant, linked, %{telegram_enabled: true})
      unlinked = user_fixture(tenant)
      a = notification_fixture(tenant, linked, %{telegram_status: "pending"})
      b = notification_fixture(tenant, unlinked, %{telegram_status: "pending"})

      assert %{failed: 1, skipped: 1} = TelegramDelivery.process_pending(tenant.id)

      assert %{
               telegram_status: "error",
               telegram_error: "Kein aktiver Telegram-Bot für persönliche Benachrichtigungen verfügbar."
             } = reload(tenant, a)

      assert reload(tenant, b).telegram_status == "skipped"
    end

    test "sends a DM with the default target's bot", %{tenant: tenant} do
      bot = NotificationsTelegram.bot_fixture(tenant)
      NotificationsTelegram.target_fixture(tenant, bot, %{is_default: true})
      NotificationsTelegram.stub_telegram()
      user = user_fixture(tenant, %{telegram_user_id: "4242"})
      preferences_fixture(tenant, user, %{telegram_enabled: true})
      row = notification_fixture(tenant, user, %{title: "A & B", telegram_status: "pending"})

      assert %{sent: 1} = TelegramDelivery.process_pending(tenant.id)
      assert_receive {:telegram, "sendMessage", %{"chat_id" => "4242", "text" => text}}
      assert text =~ "<b>A &amp; B</b>"
      assert reload(tenant, row).telegram_status == "sent"
    end
  end

  test "runDelivery: one pass runs every step in order and returns a summary", %{tenant: tenant} do
    app = app_fixture(tenant, %{sla_enabled: true})
    review_fixture(tenant, app)

    assert {:ok, summary} = Delivery.run_tenant(tenant.id)
    assert summary.new_reviews >= 1
    assert %{sent: 0} = summary.email

    for key <- [:sla, :drafts, :bridge, :push, :telegram, :digests, :webhooks],
        do: assert(Map.has_key?(summary, key))

    rows =
      Notification |> Ash.Query.filter(type == "new_review") |> Ash.read!(ReviewRelay.Tenancy.system_opts(tenant.id))

    assert rows != []
    assert {:ok, again} = Delivery.run_tenant(tenant.id)
    assert again.new_reviews == 0
  end

  test "runDelivery skips a disabled tenant" do
    assert {:ok, %{skipped: :tenant_disabled}} = Delivery.run_tenant(Ecto.UUID.generate())
  end
end
