defmodule MetriOwlWeb.Notifications.APIOperationsTest do
  @moduledoc """
  REST and MCP operations of the Notifications area (`MetriOwl.Notifications.APIOperations`,
  `MetriOwl.Notifications.DeliveryAPIOperations`): own inbox and settings for every role, isolation between users
  and tenants, SMTP / Web Push / Telegram with `notifications:manage` and write-only secrets.
  """
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.PublicFixtures
  import MetriOwl.Fixtures.Notifications
  import MetriOwl.Fixtures.NotificationsTelegram

  require Ash.Query

  alias MetriOwl.Notifications.{Mailer, Notification, Preferences, SmtpSetting, TelegramBot, TelegramTarget, WebPush}
  alias MetriOwl.Tenancy

  @own ["notifications:read", "notifications:write"]

  setup do
    MetriOwl.TestDNS.reset()
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    viewer = user_fixture(tenant, role: "viewer")
    other = user_fixture(tenant, role: "editor")
    %{tenant: tenant, admin: admin, viewer: viewer, other: other}
  end

  defp call(method, path, tenant, token, body \\ nil) do
    conn = build_conn() |> api_headers(tenant, token) |> put_req_header("accept", "application/json")

    case body do
      nil ->
        dispatch(conn, MetriOwlWeb.Endpoint, method, "/api" <> path)

      body ->
        conn
        |> put_req_header("content-type", "application/json")
        |> dispatch(MetriOwlWeb.Endpoint, method, "/api" <> path, Jason.encode!(body))
    end
  end

  defp mcp(tenant, token, name, arguments) do
    build_conn()
    |> api_headers(tenant, token)
    |> put_req_header("content-type", "application/json")
    |> post(
      "/api/mcp",
      Jason.encode!(%{jsonrpc: "2.0", id: 1, method: "tools/call", params: %{name: name, arguments: arguments}})
    )
    |> json_response(200)
  end

  defp reload(tenant, row), do: Ash.get!(Notification, row.id, Tenancy.system_opts(tenant.id))

  describe "own inbox" do
    test "lists only the caller's notifications, with unread and class filters", %{
      tenant: t,
      viewer: v,
      other: o
    } do
      mine = notification_fixture(t, v, type: "assigned", title: "Mine")
      read = notification_fixture(t, v, type: "new_review", title: "Read one", read_at: DateTime.utc_now())
      _theirs = notification_fixture(t, o, title: "Theirs")
      token = api_token(t, v, @own)

      assert %{"data" => rows, "nextCursor" => nil} = call(:get, "/v1/notifications", t, token) |> json_response(200)
      assert rows |> Enum.map(& &1["id"]) |> Enum.sort() == Enum.sort([mine.id, read.id])
      refute Enum.any?(rows, &(&1["title"] == "Theirs"))

      assert %{"data" => [%{"id" => id, "class" => "action", "read" => false, "delivery" => delivery}]} =
               call(:get, "/v1/notifications?unread=true", t, token) |> json_response(200)

      assert id == mine.id
      assert delivery["email"]["status"] == "skipped"

      assert %{"data" => [%{"id" => info_id}]} =
               call(:get, "/v1/notifications?class=info", t, token) |> json_response(200)

      assert info_id == read.id

      assert %{"data" => %{"unread" => 1, "unreadByClass" => %{"action" => 1, "info" => 0}, "inboxEnabled" => true}} =
               call(:get, "/v1/notifications/summary", t, token) |> json_response(200)
    end

    test "read-all marks the caller's notifications only; a class limits it", %{tenant: t, viewer: v, other: o} do
      action = notification_fixture(t, v, type: "assigned")
      info = notification_fixture(t, v, type: "new_review")
      theirs = notification_fixture(t, o)
      token = api_token(t, v, @own)

      assert %{"data" => %{"unread" => 1}} =
               call(:post, "/v1/notifications/read-all", t, token, %{class: "action"}) |> json_response(200)

      assert reload(t, action).read_at
      refute reload(t, info).read_at

      assert %{"data" => %{"unread" => 0}} =
               call(:post, "/v1/notifications/read-all", t, token, %{}) |> json_response(200)

      assert reload(t, info).read_at
      refute reload(t, theirs).read_at
    end

    test "one notification: own is marked, another user's is 404", %{tenant: t, viewer: v, other: o} do
      mine = notification_fixture(t, v)
      theirs = notification_fixture(t, o)
      token = api_token(t, v, @own)

      assert %{"data" => %{"id" => id, "read" => true}} =
               call(:post, "/v1/notifications/#{mine.id}/read", t, token, %{}) |> json_response(200)

      assert id == mine.id
      assert call(:post, "/v1/notifications/#{theirs.id}/read", t, token, %{}) |> json_response(404)
      refute reload(t, theirs).read_at
    end

    test "retry queues a failed email again; nothing to retry is 422; other users 404", %{
      tenant: t,
      viewer: v,
      other: o
    } do
      failed = notification_fixture(t, v, email_status: "error", email_error: "SMTP down")
      ok = notification_fixture(t, v)
      theirs = notification_fixture(t, o, email_status: "error")
      token = api_token(t, v, @own)

      assert %{"data" => %{"delivery" => %{"email" => %{"status" => "pending"}}}} =
               call(:post, "/v1/notifications/#{failed.id}/retry", t, token, %{channel: "email"}) |> json_response(202)

      assert reload(t, failed).email_status == "pending"

      assert %{"error" => "unprocessable"} =
               call(:post, "/v1/notifications/#{ok.id}/retry", t, token, %{channel: "email"}) |> json_response(422)

      assert call(:post, "/v1/notifications/#{theirs.id}/retry", t, token, %{channel: "email"}) |> json_response(404)
      assert reload(t, theirs).email_status == "error"

      assert %{"error" => "validation_failed"} =
               call(:post, "/v1/notifications/#{failed.id}/retry", t, token, %{channel: "fax"}) |> json_response(422)
    end

    test "write operations need notifications:write", %{tenant: t, viewer: v} do
      row = notification_fixture(t, v)
      token = api_token(t, v, ["notifications:read"])

      assert %{"error" => "missing_permission", "missingPermissions" => ["notifications:write"]} =
               call(:post, "/v1/notifications/read-all", t, token, %{}) |> json_response(403)

      refute reload(t, row).read_at
      assert call(:get, "/v1/notifications", t, api_token(t, v, ["reviews:read"])) |> json_response(403)
    end

    test "sales amounts in alerts and sales reports need sales:financial", %{tenant: t, admin: admin} do
      notification_fixture(t, admin,
        type: "sales_alert",
        title: "Revenue drop: 1.234,00 €",
        body: "1.234,00 € instead of 2.000,00 €"
      )

      notification_fixture(t, admin,
        type: "report",
        group_key: "report:sales:monthly",
        title: "Sales report",
        body: "Proceeds after Apple's share: 999 €"
      )

      notification_fixture(t, admin, type: "assigned", title: "Assigned to you", body: "A review")

      plain = api_token(t, admin, ["notifications:read"])
      %{"data" => rows} = call(:get, "/v1/notifications", t, plain) |> json_response(200)
      text = Jason.encode!(rows)
      refute text =~ "1.234,00" or text =~ "999 €"
      assert Enum.count(rows, & &1["textWithheld"]) == 2
      assert Enum.any?(rows, &(&1["body"] == "A review"))

      open_matrix!(t)
      financial = api_token(t, admin, ["notifications:read", "sales:financial"])
      %{"data" => rows} = call(:get, "/v1/notifications", t, financial) |> json_response(200)
      assert Jason.encode!(rows) =~ "999 €"
      refute Enum.any?(rows, & &1["textWithheld"])
    end

    test "a token of tenant B sees nothing of tenant A", %{tenant: t, viewer: v} do
      row = notification_fixture(t, v, title: "Tenant A only")
      b = TestTenants.b()
      token = api_token(b, TestTenants.admin(b), @own)

      body = call(:get, "/v1/notifications", b, token) |> json_response(200)
      refute Jason.encode!(body) =~ "Tenant A only"
      assert call(:post, "/v1/notifications/#{row.id}/read", b, token, %{}) |> json_response(404)
      refute reload(t, row).read_at
    end

    test "MCP: inbox list and read-all", %{tenant: t, viewer: v} do
      row = notification_fixture(t, v, title: "Via MCP")
      token = api_token(t, v, ["analytics:read" | @own])

      assert [%{"title" => "Via MCP"}] =
               mcp(t, token, "notifications_inbox_list", %{})["result"]["structuredContent"]["data"]

      assert %{"unread" => 0} =
               mcp(t, token, "notifications_inbox_read_all", %{})["result"]["structuredContent"]["data"]

      assert reload(t, row).read_at
    end
  end

  describe "own settings" do
    test "read and change only the sent fields; other users stay unchanged", %{tenant: t, viewer: v, other: o} do
      token = api_token(t, v, @own)

      assert %{"data" => settings} = call(:get, "/v1/notifications/settings", t, token) |> json_response(200)
      assert settings["webEnabled"] == true
      assert settings["preset"] == "balanced"

      assert Enum.any?(
               settings["matrix"],
               &match?(%{"type" => "new_review", "channel" => "push", "enabled" => true}, &1)
             )

      assert %{"data" => changed} =
               call(:patch, "/v1/notifications/settings", t, token, %{
                 emailDigestEnabled: true,
                 digestHour: 6,
                 timezone: "Europe/Berlin",
                 matrix: [%{type: "new_review", channel: "push", enabled: false}]
               })
               |> json_response(200)

      assert changed["emailDigestEnabled"] == true
      assert changed["digestHour"] == 6
      assert changed["preset"] == nil
      # unchanged fields keep their value
      assert changed["webEnabled"] == true
      assert changed["email"] == v.email

      prefs = Preferences.for_user(t.id, v.id)
      assert prefs.digest_hour == 6 and prefs.timezone == "Europe/Berlin"
      matrix = Preferences.matrix(t.id, v.id)
      refute matrix["new_review:push"]
      assert matrix["assigned:push"]
      assert Preferences.for_user(t.id, o.id).digest_hour == 8
    end

    test "invalid values are refused like in the web", %{tenant: t, viewer: v} do
      token = api_token(t, v, @own)

      assert %{"error" => "unprocessable", "detail" => detail} =
               call(:patch, "/v1/notifications/settings", t, token, %{timezone: "Mars/Olympus"}) |> json_response(422)

      assert detail =~ "time zone"

      assert %{"error" => "unprocessable"} =
               call(:patch, "/v1/notifications/settings", t, token, %{telegramEnabled: true}) |> json_response(422)

      assert %{"error" => "validation_failed", "fields" => %{"digestHour" => _}} =
               call(:patch, "/v1/notifications/settings", t, token, %{digestHour: 30}) |> json_response(422)

      assert Preferences.for_user(t.id, v.id).timezone == "Europe/Vienna"
    end

    test "preset and test push", %{tenant: t, viewer: v} do
      token = api_token(t, v, @own)

      assert %{"data" => %{"preset" => "essential"}} =
               call(:post, "/v1/notifications/settings/preset", t, token, %{preset: "essential"}) |> json_response(200)

      refute Preferences.matrix(t.id, v.id)["new_review:email"]

      assert %{"detail" => detail} = call(:post, "/v1/notifications/test-push", t, token, %{}) |> json_response(422)
      assert detail =~ "No browser is registered"
    end
  end

  describe "SMTP (notifications:manage)" do
    test "the password is write-only; private hosts are refused", %{tenant: t, admin: admin} do
      smtp_fixture(t, password_encrypted: MetriOwl.Crypto.encrypt_secret(t.id, "hunter2-secret"))
      token = full_token(t, admin)

      conn = call(:get, "/v1/delivery/smtp", t, token)

      assert %{"data" => %{"passwordConfigured" => true, "host" => "smtp.example.com"} = data} =
               json_response(conn, 200)

      refute Map.has_key?(data, "password")
      refute conn.resp_body =~ "hunter2"

      assert %{"error" => "unprocessable", "detail" => detail} =
               call(:patch, "/v1/delivery/smtp", t, token, %{host: "10.0.0.5"}) |> json_response(422)

      assert detail =~ "private"

      assert Mailer.settings(t.id).host == "smtp.example.com"

      conn =
        call(:patch, "/v1/delivery/smtp", t, token, %{
          host: "mail.example.org",
          port: 465,
          secure: true,
          password: "new-pw-1"
        })

      assert %{"data" => %{"host" => "mail.example.org", "port" => 465, "passwordConfigured" => true}} =
               json_response(conn, 200)

      refute conn.resp_body =~ "new-pw-1"
      settings = Mailer.settings(t.id)
      assert settings.from_email == "noreply@example.com" and settings.secure
      assert {:ok, "new-pw-1"} = MetriOwl.Crypto.decrypt_secret(t.id, settings.password_encrypted)

      assert %{"data" => %{"passwordConfigured" => false}} =
               call(:patch, "/v1/delivery/smtp", t, token, %{clearPassword: true}) |> json_response(200)
    end

    test "test email goes through the saved settings", %{tenant: t, admin: admin} do
      smtp_fixture(t)
      fake_smtp()
      token = full_token(t, admin)

      assert %{"data" => %{"sent" => true}} =
               call(:post, "/v1/delivery/smtp/test", t, token, %{to: "ops@example.com"}) |> json_response(200)

      assert_received {:smtp, :deliver, %Swoosh.Email{to: [{_, "ops@example.com"}]}, _config}

      # A host name that resolves to a private address is refused when connecting (no DNS rebinding).
      MetriOwl.TestDNS.put("smtp.rebind.example", [{10, 0, 0, 7}])

      Mailer.settings(t.id)
      |> Ash.Changeset.for_update(:update, %{host: "smtp.rebind.example"})
      |> Ash.update!(Tenancy.system_opts(t.id))

      assert %{"error" => "unprocessable"} =
               call(:post, "/v1/delivery/smtp/test", t, token, %{to: "ops@example.com"}) |> json_response(422)

      refute_received {:smtp, :deliver, _, _}
    end

    test "editors, unconfirmed tokens and tenant B are refused", %{tenant: t, admin: admin} do
      smtp_fixture(t, host: "smtp.tenant-a.example")
      open_matrix!(t)
      editor = user_fixture(t, role: "editor")

      assert call(:get, "/v1/delivery/smtp", t, api_token(t, editor, ["notifications:manage"])) |> json_response(403)

      # manage needs a confirmed token with an expiry date
      assert %{"error" => "missing_permission"} =
               call(:get, "/v1/delivery/smtp", t, api_token(t, admin, ["notifications:manage"])) |> json_response(403)

      b = TestTenants.b()
      body = call(:get, "/v1/delivery/smtp", b, full_token(b, TestTenants.admin(b))) |> json_response(200)
      refute Jason.encode!(body) =~ "tenant-a"
      assert Ash.read!(SmtpSetting, Tenancy.system_opts(t.id)) |> length() == 1
    end
  end

  describe "Web Push (notifications:manage)" do
    test "generate keys, never return the private key, turn off and on", %{tenant: t, admin: admin} do
      token = full_token(t, admin)

      assert %{"data" => %{"configured" => false}} = call(:get, "/v1/delivery/push", t, token) |> json_response(200)

      assert %{"error" => "unprocessable"} =
               call(:patch, "/v1/delivery/push", t, token, %{enabled: true}) |> json_response(422)

      conn = call(:post, "/v1/delivery/push/keys", t, token, %{subject: "mailto:ops@example.com"})
      assert %{"data" => %{"configured" => true, "enabled" => true, "publicKey" => key}} = json_response(conn, 200)
      assert key == WebPush.settings(t.id).public_key
      refute conn.resp_body =~ "privateKey"

      assert %{"error" => "unprocessable"} =
               call(:post, "/v1/delivery/push/keys", t, token, %{subject: "not-a-contact"}) |> json_response(422)

      assert %{"data" => %{"enabled" => false}} =
               call(:patch, "/v1/delivery/push", t, token, %{enabled: false}) |> json_response(200)

      refute WebPush.settings(t.id).enabled
    end
  end

  describe "Telegram (notifications:manage)" do
    test "bots: create, update, delete; the token is never returned", %{tenant: t, admin: admin} do
      stub_telegram()
      token = full_token(t, admin)

      conn = call(:post, "/v1/telegram/bots", t, token, %{name: "Support bot", token: token()})
      assert %{"data" => %{"id" => id, "name" => "Support bot", "tokenConfigured" => true}} = json_response(conn, 201)
      refute conn.resp_body =~ token()
      assert_received {:telegram, "getMe", _}

      assert %{"error" => "unprocessable"} =
               call(:post, "/v1/telegram/bots", t, token, %{name: "Bad", token: "nope"}) |> json_response(422)

      assert %{"data" => [%{"id" => ^id}]} = call(:get, "/v1/telegram/bots", t, token) |> json_response(200)

      assert %{"data" => %{"enabled" => false, "name" => "Support bot"}} =
               call(:patch, "/v1/telegram/bots/#{id}", t, token, %{enabled: false}) |> json_response(200)

      refute Ash.get!(TelegramBot, id, Tenancy.system_opts(t.id)).enabled
      assert call(:patch, "/v1/telegram/bots/unknown", t, token, %{enabled: true}) |> json_response(404)

      assert %{"data" => %{"deleted" => true}} =
               call(:delete, "/v1/telegram/bots/#{id}", t, token) |> json_response(200)

      assert {:error, _} = Ash.get(TelegramBot, id, Tenancy.system_opts(t.id))
    end

    test "targets: create, update, test message, delete", %{tenant: t, admin: admin} do
      stub_telegram()
      bot = bot_fixture(t)
      token = full_token(t, admin)

      assert %{"data" => %{"id" => id, "chatId" => "-1001", "allowedUserIds" => ["42"], "isDefault" => true}} =
               call(:post, "/v1/telegram/targets", t, token, %{
                 botId: bot.id,
                 name: "Team chat",
                 chatId: "-1001",
                 allowedUserIds: ["42"],
                 isDefault: true
               })
               |> json_response(201)

      assert %{"error" => "unprocessable"} =
               call(:post, "/v1/telegram/targets", t, token, %{botId: bot.id, name: "Dup", chatId: "-1001"})
               |> json_response(422)

      assert %{"data" => %{"name" => "Renamed", "chatId" => "-1001", "isDefault" => true}} =
               call(:patch, "/v1/telegram/targets/#{id}", t, token, %{name: "Renamed"}) |> json_response(200)

      assert %{"data" => %{"sent" => true}} =
               call(:post, "/v1/telegram/targets/#{id}/test", t, token, %{locale: "en"}) |> json_response(200)

      assert_received {:telegram, "sendMessage", %{"chat_id" => "-1001", "text" => text}}
      assert text =~ "test message"

      assert [%{"id" => ^id}] =
               mcp(t, token, "notifications_telegram_targets_list", %{})["result"]["structuredContent"]["data"]

      assert call(:delete, "/v1/telegram/targets/#{id}", t, token) |> json_response(200)
      assert {:error, _} = Ash.get(TelegramTarget, id, Tenancy.system_opts(t.id))
    end

    test "tenant B cannot reach tenant A's bots", %{tenant: t} do
      bot = bot_fixture(t)
      b = TestTenants.b()
      token = full_token(b, TestTenants.admin(b))

      assert call(:get, "/v1/telegram/bots/#{bot.id}", b, token) |> json_response(404)
      assert call(:delete, "/v1/telegram/bots/#{bot.id}", b, token) |> json_response(404)
      assert Ash.get!(TelegramBot, bot.id, Tenancy.system_opts(t.id))
    end
  end

  test "delivery notifications of other users stay untouched by read-all over MCP", %{tenant: t, viewer: v, other: o} do
    theirs = notification_fixture(t, o)
    token = api_token(t, v, ["analytics:read" | @own])
    assert mcp(t, token, "notifications_inbox_read_all", %{})["result"]["structuredContent"]
    refute reload(t, theirs).read_at

    assert Notification
           |> Ash.Query.filter(user_id == ^o.id and is_nil(read_at))
           |> Ash.count!(Tenancy.system_opts(t.id)) == 1
  end
end
