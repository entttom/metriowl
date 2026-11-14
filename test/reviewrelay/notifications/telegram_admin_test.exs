defmodule ReviewRelay.Notifications.TelegramAdminTest do
  # Port of src/app/api/telegram/{bots,targets}/{create,update,delete}/route.ts.
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.Fixtures.NotificationsTelegram
  require Ash.Query

  alias ReviewRelay.Notifications.{Data, TelegramBot, TelegramTarget}
  alias ReviewRelay.Telegram.Admin

  setup do
    tenant = TestTenants.a()
    %{tenant: tenant, actor: actor(tenant, TestTenants.admin(tenant))}
  end

  defp error_de({:error, %{de: de}, _}), do: de

  test "bot create checks name, token format and getMe; the token is stored encrypted", %{tenant: tenant, actor: actor} do
    stub_telegram()
    assert error_de(Admin.create_bot(actor, %{"name" => "", "token" => token()})) =~ "Namen"
    assert error_de(Admin.create_bot(actor, %{"name" => "Bot", "token" => ""})) == "Der Telegram-Bot-Token fehlt."

    assert error_de(Admin.create_bot(actor, %{"name" => "Bot", "token" => "abc"})) ==
             "Der Telegram-Bot-Token hat kein gültiges Format."

    refute_received {:telegram, "getMe", _}

    assert {:ok, %{de: "Telegram-Bot @bot wurde erfolgreich verbunden."}, nil} =
             Admin.create_bot(actor, %{"name" => "Bot", "token" => token()})

    assert_received {:telegram, "getMe", _}
    [bot] = Admin.bots(actor)
    assert bot.username == "bot"
    assert {:ok, token()} == ReviewRelay.Crypto.decrypt_secret(tenant.id, bot.token_encrypted)
  end

  test "rejected getMe shows the friendly Telegram error", %{actor: actor} do
    stub_telegram(self(), fn _, _ -> {401, %{"ok" => false, "description" => "Unauthorized"}} end)

    assert {:error, %{de: "Telegram hat den Bot-Token abgelehnt."}, _} =
             Admin.create_bot(actor, %{"name" => "Bot", "token" => token()})
  end

  test "a token of another bot account resets the polling offset", %{tenant: tenant, actor: actor} do
    stub_telegram()
    bot = bot_fixture(tenant, %{update_offset: 50})
    params = %{"botId" => bot.id, "name" => "Neu", "enabled" => "1"}

    assert {:ok, %{de: "Telegram-Bot „Neu“ wurde gespeichert."}, nil} = Admin.update_bot(actor, params)
    assert Data.reload(tenant.id, bot).update_offset == 50

    assert {:ok, _, _} = Admin.update_bot(actor, Map.put(params, "token", "123456:ZZZZZZZZZZZZZZZZZZZZZZZZZZ"))
    assert Data.reload(tenant.id, bot).update_offset == 50

    assert {:ok, %{de: "Telegram-Bot „Neu“ wurde mit neuem Token gespeichert."}, _} =
             Admin.update_bot(actor, Map.put(params, "token", "999999:ZZZZZZZZZZZZZZZZZZZZZZZZZZ"))

    assert Data.reload(tenant.id, bot).update_offset == 0

    assert {:ok, %{de: "Telegram-Bot „Neu“ wurde deaktiviert."}, _} =
             Admin.update_bot(actor, Map.delete(params, "enabled"))
  end

  test "bots/targets with delivered reviews cannot be deleted; deleting a bot removes its targets", %{
    tenant: tenant,
    actor: actor
  } do
    bot = bot_fixture(tenant)
    target = target_fixture(tenant, bot)
    app = app_fixture(tenant)
    review = review_fixture(tenant, app)

    delivery =
      create!(tenant, ReviewRelay.Reviews.ReviewDelivery, %{
        review_id: review.id,
        target_id: target.id,
        telegram_message_id: "1",
        telegram_chat_id: target.chat_id
      })

    assert error_de(Admin.delete_bot(actor, %{"botId" => bot.id})) =~ "hat bereits 1 Review(s) zugestellt"
    assert error_de(Admin.delete_target(actor, %{"targetId" => target.id})) =~ "hat bereits 1 Review(s) erhalten"

    Ash.destroy!(delivery, ReviewRelay.Tenancy.system_opts(tenant.id))

    assert {:ok, %{de: "Telegram-Bot „" <> _}, nil} = Admin.delete_bot(actor, %{"botId" => bot.id})
    assert Data.get(TelegramBot, tenant.id, bot.id) == nil
    assert Data.get(TelegramTarget, tenant.id, target.id) == nil
  end

  test "target validations, uniqueness and a single default target", %{tenant: tenant, actor: actor} do
    bot = bot_fixture(tenant)
    base = %{"botId" => bot.id, "name" => "Team", "chatId" => "-100123", "isDefault" => "1"}

    assert error_de(Admin.create_target(actor, Map.put(base, "botId", ""))) == "Bitte einen Telegram-Bot auswählen."
    assert error_de(Admin.create_target(actor, Map.put(base, "chatId", "abc"))) == "Die Telegram-Chat-ID ist ungültig."

    assert error_de(Admin.create_target(actor, Map.put(base, "allowedUserIds", "1, x"))) ==
             "Mindestens eine erlaubte Telegram-User-ID ist ungültig."

    assert {:ok, _, _} = Admin.create_target(actor, Map.put(base, "allowedUserIds", "5, 5, 6"))
    assert error_de(Admin.create_target(actor, base)) == "Dieses Telegram-Ziel ist bereits vorhanden."
    assert {:ok, _, _} = Admin.create_target(actor, %{base | "chatId" => "-100999", "name" => "Second"})

    targets = Admin.targets(actor)
    assert [%{name: "Second"}] = Enum.filter(targets, & &1.is_default)
    first = Enum.find(targets, &(&1.name == "Team"))
    assert first.allowed_user_ids == "5,6"

    second = Enum.find(targets, &(&1.name == "Second"))

    assert {:ok, _, %{de: "Es ist jetzt kein Standardziel mehr gesetzt." <> _}} =
             Admin.update_target(actor, %{
               "targetId" => second.id,
               "botId" => bot.id,
               "name" => "Second",
               "chatId" => "-100999",
               "enabled" => "1"
             })

    assert error_de(
             Admin.update_target(actor, %{
               "targetId" => second.id,
               "botId" => bot.id,
               "name" => "Second",
               "chatId" => "-100123"
             })
           ) == "Dieses Telegram-Ziel ist bereits vorhanden."
  end

  test "an admin of tenant B cannot see or change tenant A's bots", %{tenant: tenant} do
    bot = bot_fixture(tenant)
    other = TestTenants.b()
    actor_b = actor(other, TestTenants.admin(other))

    assert Admin.bots(actor_b) == []
    assert error_de(Admin.delete_bot(actor_b, %{"botId" => bot.id})) == "Der Telegram-Bot wurde nicht gefunden."
    assert Data.get(TelegramBot, tenant.id, bot.id)
  end

  describe "send_test_message/3" do
    test "sends a localized test message to the target chat and audits it", %{tenant: tenant, actor: actor} do
      stub_telegram()
      bot = bot_fixture(tenant)
      target = target_fixture(tenant, bot, %{name: "Support <DE>", chat_id: "-1001"})

      assert {:ok, %{de: "Testnachricht an „Support <DE>“ wurde gesendet."}, %{de: "Prüfe den Chat" <> _}} =
               Admin.send_test_message(actor, %{"targetId" => target.id}, "de")

      assert_received {:telegram, "sendMessage", %{"chat_id" => "-1001", "text" => text, "parse_mode" => "HTML"}}
      assert text =~ "ReviewRelay-Testnachricht"
      assert text =~ "Support &lt;DE&gt;"
      assert text =~ "/status"

      assert {:ok, %{en: "Test message to “Support <DE>” was sent."}, _} =
               Admin.send_test_message(actor, %{"targetId" => target.id}, "en")

      assert_received {:telegram, "sendMessage", %{"text" => "<b>✅ ReviewRelay test message</b>" <> _}}

      assert [_, _] =
               ReviewRelay.Accounts.AuditLog
               |> Ash.Query.filter(event == "telegram.target_test_sent" and entity_id == ^target.id)
               |> Ash.read!(ReviewRelay.Tenancy.system_opts(tenant.id))
    end

    test "disabled targets and bots are refused without calling Telegram", %{tenant: tenant, actor: actor} do
      stub_telegram()
      bot = bot_fixture(tenant)
      disabled_target = target_fixture(tenant, bot, %{name: "Aus", enabled: false})

      assert error_de(Admin.send_test_message(actor, %{"targetId" => disabled_target.id})) ==
               "„Aus“ ist deaktiviert und erhält keine Nachrichten."

      disabled_bot = bot_fixture(tenant, %{name: "Stiller Bot", enabled: false})
      target = target_fixture(tenant, disabled_bot)

      assert error_de(Admin.send_test_message(actor, %{"targetId" => target.id})) ==
               "Der Telegram-Bot „Stiller Bot“ ist deaktiviert."

      assert error_de(Admin.send_test_message(actor, %{"targetId" => ""})) == "Das Telegram-Ziel wurde nicht gefunden."
      refute_received {:telegram, "sendMessage", _}
    end

    test "a Telegram error is shown as a friendly message", %{tenant: tenant, actor: actor} do
      stub_telegram(self(), fn _, _ -> {400, %{"ok" => false, "description" => "Bad Request: chat not found"}} end)
      target = target_fixture(tenant, bot_fixture(tenant))

      assert {:error, %ReviewRelay.UserError{}, _} = Admin.send_test_message(actor, %{"targetId" => target.id})
    end

    test "an admin of tenant B cannot send to tenant A's target", %{tenant: tenant} do
      stub_telegram()
      target = target_fixture(tenant, bot_fixture(tenant))
      other = TestTenants.b()

      assert error_de(Admin.send_test_message(actor(other, TestTenants.admin(other)), %{"targetId" => target.id})) ==
               "Das Telegram-Ziel wurde nicht gefunden."

      refute_received {:telegram, "sendMessage", _}
    end
  end

  test "editors cannot manage bots (admin policy)", %{tenant: tenant} do
    stub_telegram()
    editor = user_fixture(tenant, %{role: "editor"})
    assert {:error, _, _} = Admin.create_bot(actor(tenant, editor), %{"name" => "Bot", "token" => token()})
  end
end
