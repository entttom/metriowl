defmodule MetriOwl.Notifications.NoiseTest do
  @moduledoc """
  Less notification noise (docs/NOTIFICATIONS_CONCEPT.md): urgency classes and their default channels, presets,
  muted apps, report toggles, group keys and opt-in dedupe in `Core.create/4`, the hourly push/Telegram budget with
  one summary, push tags per type and the pruning of old read reports.
  """
  use MetriOwl.DataCase, async: false

  import MetriOwl.Fixtures.Notifications
  alias MetriOwl.Fixtures.NotificationsTelegram
  require Ash.Query

  alias MetriOwl.Notifications.{
    Core,
    Delivery,
    Notification,
    Preferences,
    PushSubscription,
    TelegramDelivery,
    Throttle,
    WebPush
  }

  setup do
    MetriOwl.TestDNS.reset()
    tenant = TestTenants.a()
    %{tenant: tenant, admin: TestTenants.admin(tenant)}
  end

  defp reload(tenant, row), do: Ash.get!(Notification, row.id, MetriOwl.Tenancy.system_opts(tenant.id))

  defp rows(tenant, user) do
    user_id = user.id

    Notification
    |> Ash.Query.filter(user_id == ^user_id)
    |> Ash.Query.sort(created_at: :asc)
    |> Ash.read!(MetriOwl.Tenancy.system_opts(tenant.id))
  end

  describe "classes and defaults" do
    test "every type has one class; action types are critical" do
      assert Preferences.types() |> length() == 14
      assert Preferences.class("assigned") == :action
      assert Preferences.class("source_error") == :action
      assert Preferences.class("trend_alert") == :info
      assert Preferences.class("sales_alert") == :info
      assert Preferences.class("support_message") == :info
      assert Preferences.class("report") == :report
      assert Preferences.critical?("mention")
      refute Preferences.critical?("new_review")

      grouped = Preferences.types_by_class()
      assert Enum.map(grouped, &elem(&1, 0)) == [:action, :info, :report]
      assert grouped |> Enum.flat_map(&elem(&1, 1)) |> Enum.sort() == Enum.sort(Preferences.types())
    end

    test "cells without a stored row take the class default; stored cells win", %{tenant: tenant} do
      user = user_fixture(tenant)
      matrix = Preferences.matrix(tenant.id, user.id)

      assert matrix["escalation:push"] and matrix["escalation:telegram"]
      assert matrix["trend_alert:web"] and matrix["trend_alert:email"]
      refute matrix["trend_alert:push"] or matrix["trend_alert:telegram"]
      refute matrix["report:push"] or matrix["report:telegram"]
      assert matrix["new_review:push"]

      matrix_cell(tenant, user, "report", "push", true)
      assert Preferences.matrix(tenant.id, user.id)["report:push"]
    end

    test "push for new reviews only up to the push star threshold", %{tenant: tenant} do
      user = user_fixture(tenant)
      preferences_fixture(tenant, user, %{push_enabled: true, new_review_push_max_rating: 2})
      ctx = Preferences.load(tenant.id, user.id)

      assert Preferences.channel_enabled?(ctx, "new_review", "push", 2)
      refute Preferences.channel_enabled?(ctx, "new_review", "push", 3)
      assert Preferences.channel_enabled?(ctx, "new_review", "web", 5)
    end

    test "presets: essential keeps only action types outside the inbox; all enables everything" do
      essential = Preferences.preset_matrix("essential")
      assert essential["assigned:push"] and essential["report:web"]
      refute essential["new_review:push"] or essential["report:email"]

      assert Preferences.preset_matrix("all") |> Map.values() |> Enum.all?()
      assert Preferences.matching_preset(Preferences.preset_matrix("balanced")) == "balanced"
      assert Preferences.matching_preset(Map.put(essential, "report:email", true)) == nil
    end
  end

  describe "Core.create guards" do
    test "muted apps drop hints and reports, never action items", %{tenant: tenant} do
      app = app_fixture(tenant)
      user = user_fixture(tenant)
      preferences_fixture(tenant, user, %{muted_app_ids_json: Jason.encode!([app.id])})

      assert :skipped = Core.create(tenant.id, user.id, "trend_alert", title: "T", app_id: app.id)
      assert :skipped = Core.create(tenant.id, user.id, "report", title: "R", app_id: app.id)
      assert {:ok, _} = Core.create(tenant.id, user.id, "escalation", title: "E", app_id: app.id)
      assert {:ok, _} = Core.create(tenant.id, user.id, "trend_alert", title: "Other app", app_id: nil)
    end

    test "report toggles", %{tenant: tenant} do
      user = user_fixture(tenant)
      preferences_fixture(tenant, user, %{report_brief_enabled: false})

      assert :skipped = Core.create(tenant.id, user.id, "report", title: "B", report_kind: "brief")
      assert {:ok, _} = Core.create(tenant.id, user.id, "report", title: "W", report_kind: "weekly")
    end

    test "a group key exists once per user", %{tenant: tenant} do
      user = user_fixture(tenant)
      other = user_fixture(tenant)

      assert {:ok, _} = Core.create(tenant.id, user.id, "report", title: "A", group_key: "report:x:1")
      assert :skipped = Core.create(tenant.id, user.id, "report", title: "B", group_key: "report:x:1")
      assert {:ok, _} = Core.create(tenant.id, other.id, "report", title: "A", group_key: "report:x:1")
    end

    test "dedupe is opt-in and ignores notifications about reviews", %{tenant: tenant} do
      user = user_fixture(tenant)
      app = app_fixture(tenant)
      opts = [title: "Fix unvollständig", body: "3 neue Reviews", app_id: app.id]

      assert {:ok, _} = Core.create(tenant.id, user.id, "escalation", [dedupe: true] ++ opts)
      assert :skipped = Core.create(tenant.id, user.id, "escalation", [dedupe: true] ++ opts)
      assert {:ok, _} = Core.create(tenant.id, user.id, "escalation", opts)
      assert {:ok, _} = Core.create(tenant.id, user.id, "escalation", [dedupe: true, app_id: nil] ++ opts)
    end
  end

  describe "push budget" do
    setup %{tenant: tenant, admin: admin} do
      {:ok, _} = WebPush.generate(actor(tenant, admin), "mailto:ops@example.com")
      user = user_fixture(tenant)
      preferences_fixture(tenant, user, %{push_enabled: true})
      {ua_public, _} = :crypto.generate_key(:ecdh, :prime256v1)

      create!(tenant, PushSubscription, %{
        user_id: user.id,
        endpoint: "https://push.example.com/s/#{unique()}",
        p256dh: Base.url_encode64(ua_public, padding: false),
        auth: Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)
      })

      test_pid = self()

      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        send(test_pid, :push_sent)
        Plug.Conn.send_resp(conn, 201, "")
      end)

      %{user: user}
    end

    test "hints beyond the hourly budget stay in the inbox, one summary is pushed, action items still go out", %{
      tenant: tenant,
      user: user
    } do
      sent_at = DateTime.add(DateTime.utc_now(), -10, :minute)

      for _ <- 1..Throttle.hourly_budget(),
          do: notification_fixture(tenant, user, %{type: "new_review", push_status: "sent", push_sent_at: sent_at})

      # new reviews are pushed by default (hint class)
      hints = for _ <- 1..3, do: notification_fixture(tenant, user, %{type: "new_review", push_status: "pending"})
      action = notification_fixture(tenant, user, %{type: "assigned", push_status: "pending"})

      assert %{sent: 1, skipped: 3} = WebPush.process_pending(tenant.id)

      for hint <- hints do
        assert %{push_status: "skipped", push_error: note} = reload(tenant, hint)
        assert note == Throttle.note("push")
      end

      assert reload(tenant, action).push_status == "sent"
      # the action push and one summary
      assert_received :push_sent
      assert_received :push_sent
      refute_received :push_sent

      # further skips in the same hour stay silent
      notification_fixture(tenant, user, %{type: "new_review", push_status: "pending"})
      assert %{skipped: 1} = WebPush.process_pending(tenant.id)
      refute_received :push_sent
    end

    test "reading old held-back notifications does not suppress the summary of a new flood", %{
      tenant: tenant,
      user: user
    } do
      sent_at = DateTime.add(DateTime.utc_now(), -10, :minute)
      two_hours_ago = NaiveDateTime.add(NaiveDateTime.utc_now(), -2, :hour)

      for _ <- 1..Throttle.hourly_budget(),
          do: notification_fixture(tenant, user, %{type: "new_review", push_status: "sent", push_sent_at: sent_at})

      # held back two hours ago (its summary went out then) …
      old =
        notification_fixture(tenant, user, %{
          type: "new_review",
          push_status: "skipped",
          push_error: Throttle.note("push")
        })

      MetriOwl.Repo.query!(
        ~s(UPDATE "#{MetriOwl.Tenancy.prefix(tenant.id)}".notifications SET updated_at = $1 WHERE id = $2),
        [two_hours_ago, old.id]
      )

      # … and marked read in the inbox just now (this touches updated_at)
      {:ok, _} = MetriOwl.Notifications.Inbox.mark_read(actor(tenant, user), old.id)

      notification_fixture(tenant, user, %{type: "new_review", push_status: "pending"})
      assert %{skipped: 1} = WebPush.process_pending(tenant.id)
      assert_received :push_sent
    end

    test "push tags group hints by type and keep one tag per action item", %{tenant: tenant, user: user} do
      hint = notification_fixture(tenant, user, %{type: "new_review"})
      action = notification_fixture(tenant, user, %{type: "mention"})
      assert WebPush.push_tag(hint) == "metriowl-new_review"
      assert WebPush.push_tag(action) == "metriowl-#{action.id}"
    end
  end

  test "Telegram has the same hourly budget with one summary message", %{tenant: tenant} do
    bot = NotificationsTelegram.bot_fixture(tenant)
    NotificationsTelegram.target_fixture(tenant, bot, %{is_default: true})
    NotificationsTelegram.stub_telegram()
    user = user_fixture(tenant, %{telegram_user_id: "4242"})
    preferences_fixture(tenant, user, %{telegram_enabled: true})
    matrix_cell(tenant, user, "report", "telegram", true)
    sent_at = DateTime.add(DateTime.utc_now(), -5, :minute)

    for _ <- 1..Throttle.hourly_budget(),
        do: notification_fixture(tenant, user, %{type: "report", telegram_status: "sent", telegram_sent_at: sent_at})

    held = notification_fixture(tenant, user, %{type: "report", telegram_status: "pending"})

    assert %{skipped: 1, sent: 0} = TelegramDelivery.process_pending(tenant.id)
    assert reload(tenant, held).telegram_error == Throttle.note("telegram")
    assert_receive {:telegram, "sendMessage", %{"chat_id" => "4242", "text" => text}}
    assert text =~ "1 weitere Benachrichtigung wartet im Posteingang."
  end

  test "pruning removes reports read more than 30 days ago, nothing else", %{tenant: tenant} do
    user = user_fixture(tenant)
    old = DateTime.add(DateTime.utc_now(), -31, :day)
    recent = DateTime.add(DateTime.utc_now(), -2, :day)

    gone = notification_fixture(tenant, user, %{type: "report", read_at: old})
    kept_recent = notification_fixture(tenant, user, %{type: "report", read_at: recent})
    kept_unread = notification_fixture(tenant, user, %{type: "report"})
    kept_other = notification_fixture(tenant, user, %{type: "trend_alert", read_at: old})

    assert {:ok, %{status: :success}} = Delivery.prune(tenant.id)

    ids = tenant |> rows(user) |> Enum.map(& &1.id) |> MapSet.new()
    refute MapSet.member?(ids, gone.id)
    assert Enum.all?([kept_recent, kept_unread, kept_other], &MapSet.member?(ids, &1.id))
  end

  test "pruning stays inside the tenant", %{tenant: tenant} do
    tenant_b = TestTenants.b()
    user_b = user_fixture(tenant_b)
    old = DateTime.add(DateTime.utc_now(), -31, :day)
    row_b = notification_fixture(tenant_b, user_b, %{type: "report", read_at: old})

    Delivery.prune(tenant.id)
    assert reload(tenant_b, row_b).id == row_b.id
  end
end
