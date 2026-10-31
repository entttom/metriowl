defmodule ReviewRelay.Telegram.PollerTest do
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.Fixtures.NotificationsTelegram

  alias ReviewRelay.Notifications.{Data, TelegramBot}
  alias ReviewRelay.Telegram.Bots

  setup do
    on_exit(fn -> Bots.stop_all() end)
    tenant = TestTenants.a()
    %{tenant: tenant}
  end

  defp opts, do: [callers: [self()], poll_timeout: 0, retry_ms: 30]

  # getUpdates answers the given batches once each, then empty lists (slowed down to avoid a hot loop).
  defp stub_updates(batches, extra \\ fn _method, _payload -> :default end) do
    {:ok, agent} = Agent.start_link(fn -> batches end)

    stub_telegram(self(), fn
      "getUpdates", _payload ->
        case Agent.get_and_update(agent, fn
               [next | rest] -> {next, rest}
               [] -> {nil, []}
             end) do
          nil ->
            Process.sleep(20)
            {200, %{"ok" => true, "result" => []}}

          {status, json} ->
            {status, json}

          updates ->
            {200, %{"ok" => true, "result" => updates}}
        end

      method, payload ->
        extra.(method, payload)
    end)
  end

  defp wait_until(fun, attempts \\ 100) do
    cond do
      fun.() -> :ok
      attempts == 0 -> flunk("condition not reached")
      true -> Process.sleep(20) && wait_until(fun, attempts - 1)
    end
  end

  test "runTelegramLoop: setup on token, offset committed before handling even when an update fails", %{tenant: tenant} do
    bot = bot_fixture(tenant)
    target = target_fixture(tenant, bot)
    chat = String.to_integer(target.chat_id)
    user_fixture(tenant, %{role: "admin", telegram_user_id: "700"})

    bad = %{
      "update_id" => 10,
      "callback_query" => %{"id" => "cb-bad", "data" => %{"broken" => true}, "from" => %{"id" => 700}}
    }

    good = message_update(chat, 700, "/chatid", update_id: 11)
    stub_updates([[bad, good]])

    :ok = Bots.reconcile([tenant.id], opts())

    assert_receive {:telegram, "deleteWebhook", %{"drop_pending_updates" => false}}, 2000
    assert_receive {:telegram, "setMyCommands", %{"commands" => _}}, 2000
    assert_receive {:telegram, "setChatMenuButton", %{"menu_button" => %{"type" => "commands"}}}, 2000

    assert_receive {:telegram, "answerCallbackQuery",
                    %{"callback_query_id" => "cb-bad", "text" => "Aktion fehlgeschlagen"}},
                   2000

    assert_receive {:telegram, "sendMessage", %{"text" => text}}, 2000
    assert text =~ "Telegram IDs"

    wait_until(fn -> Data.get(TelegramBot, tenant.id, bot.id).update_offset == 12 end)
    stored = Data.get(TelegramBot, tenant.id, bot.id)
    assert stored.polling_last_ok_at
    assert is_nil(stored.last_error)
  end

  test "unauthorized updates are rejected and audited", %{tenant: tenant} do
    bot = bot_fixture(tenant)
    stub_updates([[callback_update(-5, 701, "menu:pending", update_id: 3)]])
    :ok = Bots.reconcile([tenant.id], opts())

    assert_receive {:telegram, "answerCallbackQuery", %{"text" => "Nicht berechtigt"}}, 2000
    assert_receive {:telegram, "sendMessage", %{"text" => "<b>Aktion nicht erlaubt</b>\n" <> _}}, 2000
    wait_until(fn -> Data.get(TelegramBot, tenant.id, bot.id).update_offset == 4 end)
  end

  test "API errors are stored as last_error and retried", %{tenant: tenant} do
    bot = bot_fixture(tenant)
    stub_updates([{401, %{"ok" => false, "description" => "Unauthorized"}}])
    :ok = Bots.reconcile([tenant.id], opts())

    wait_until(fn -> (Data.get(TelegramBot, tenant.id, bot.id).last_error || "") =~ "Bot-Token abgelehnt" end)
    # the retry succeeds (empty batch) and clears the error again
    wait_until(fn -> is_nil(Data.get(TelegramBot, tenant.id, bot.id).last_error) end)
  end

  test "the loop stops when the bot is disabled; reconcile starts one poller per enabled bot and stops the rest", %{
    tenant: tenant
  } do
    stub_updates([])
    bot = bot_fixture(tenant)
    other = bot_fixture(tenant)
    _disabled = bot_fixture(tenant, %{enabled: false})

    :ok = Bots.reconcile([tenant.id], opts())
    :ok = Bots.reconcile([tenant.id], opts())
    running = Bots.running()
    assert running |> Enum.map(&elem(&1, 1)) |> Enum.sort() == Enum.sort([bot.id, other.id])

    {_, _, pid} = Enum.find(running, &(elem(&1, 1) == bot.id))
    ref = Process.monitor(pid)
    Data.update!(tenant.id, Data.get(TelegramBot, tenant.id, bot.id), %{enabled: false})
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 2000

    :ok = Bots.reconcile([], opts())
    wait_until(fn -> Bots.running() == [] end)
  end

  test "a transient error while reading a tenant's bots keeps its running pollers" do
    key = {:telegram_poller, "not-a-tenant id", "bot-x"}
    name = {:via, Registry, {ReviewRelay.Registry, key}}

    {:ok, pid} =
      DynamicSupervisor.start_child(ReviewRelay.Telegram.BotSupervisor, %{
        id: :fake_poller,
        start: {Agent, :start_link, [fn -> nil end, [name: name]]}
      })

    assert [{"not-a-tenant id", "bot-x", ^pid}] = Bots.running()
    ExUnit.CaptureLog.capture_log(fn -> :ok = Bots.reconcile(["not-a-tenant id"], opts()) end)
    assert Process.alive?(pid)

    # without the tenant in the list (disabled), the poller is stopped as before
    :ok = Bots.reconcile([], opts())
    refute Process.alive?(pid)
  end

  test "cross-tenant: reconcile for tenant A never starts pollers for tenant B's bots", %{tenant: tenant} do
    stub_updates([])
    bot_b = bot_fixture(TestTenants.b())
    bot_a = bot_fixture(tenant)
    :ok = Bots.reconcile([tenant.id], opts())
    assert [{tenant_id, bot_id, _}] = Bots.running()
    assert {tenant_id, bot_id} == {tenant.id, bot_a.id}
    refute bot_id == bot_b.id
  end
end
