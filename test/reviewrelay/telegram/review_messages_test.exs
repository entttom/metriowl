defmodule ReviewRelay.Telegram.ReviewMessagesTest do
  use ReviewRelay.DataCase, async: true

  import ReviewRelay.Fixtures.NotificationsTelegram
  require Ash.Query

  alias ReviewRelay.Accounts.AuditLog
  alias ReviewRelay.Notifications.Data
  alias ReviewRelay.Reviews.ReviewDelivery
  alias ReviewRelay.Telegram.{API, ReviewMessages}

  setup do
    tenant = TestTenants.a()
    %{tenant: tenant, app: app_fixture(tenant)}
  end

  test "notifyReview without a target keeps the review new with an explanation", %{tenant: tenant, app: app} do
    review = review_fixture(tenant, app, %{status: "new"})
    assert :ok = ReviewMessages.notify_review(tenant.id, review)
    stored = Data.review(tenant.id, review.id)
    assert stored.status == "new"
    assert stored.error =~ "Kein Telegram-Ziel konfiguriert"
  end

  test "notifyReview sends to the default target, records the delivery and marks the review notified", %{
    tenant: tenant,
    app: app
  } do
    stub_telegram()
    bot = bot_fixture(tenant)
    target = target_fixture(tenant, bot, %{is_default: true})
    review = review_fixture(tenant, app, %{status: "new", title: "Absturz <beim> Start", rating: 1})

    assert :ok = ReviewMessages.notify_review(tenant.id, review.id)
    assert_received {:telegram, "sendMessage", %{"chat_id" => chat_id, "text" => text, "reply_markup" => markup}}
    assert chat_id == target.chat_id
    assert text =~ "<b>#{app.name}</b> — ★☆☆☆☆"
    assert text =~ "Absturz &lt;beim&gt; Start"
    assert [[%{"callback_data" => "draft:" <> _}, _], _] = markup["inline_keyboard"]

    assert [%{target_id: target_id, telegram_chat_id: ^chat_id}] =
             ReviewDelivery |> Ash.Query.filter(review_id == ^review.id) |> Ash.read!(Data.opts(tenant.id))

    assert target_id == target.id
    assert Data.review(tenant.id, review.id).status == "notified"
    assert [_] = AuditLog |> Ash.Query.filter(event == "review.notified") |> Ash.read!(Data.opts(tenant.id))
  end

  test "an app's own target wins over the default target", %{tenant: tenant, app: app} do
    stub_telegram()
    bot = bot_fixture(tenant)
    target_fixture(tenant, bot, %{is_default: true})
    own = target_fixture(tenant, bot)
    app = Data.update!(tenant.id, app, %{telegram_target_id: own.id})
    review = review_fixture(tenant, app)
    assert :ok = ReviewMessages.notify_review(tenant.id, review)
    assert_received {:telegram, "sendMessage", %{"chat_id" => chat_id}}
    assert chat_id == own.chat_id
  end

  test "a target whose bot is disabled gets no review message (disabled bots send nothing)", %{
    tenant: tenant,
    app: app
  } do
    stub_telegram()
    bot = bot_fixture(tenant, %{enabled: false})
    target_fixture(tenant, bot, %{is_default: true})
    review = review_fixture(tenant, app, %{status: "new"})

    # like a missing target: no failure, the review stays new with a hint (no red "error" status in the list)
    assert :ok = ReviewMessages.notify_review(tenant.id, review)
    refute_received {:telegram, "sendMessage", _}
    stored = Data.review(tenant.id, review.id)
    assert stored.status == "new"
    assert stored.error =~ "ist deaktiviert"
    assert [] = ReviewDelivery |> Ash.Query.filter(review_id == ^review.id) |> Ash.read!(Data.opts(tenant.id))
  end

  test "a Telegram refusal is returned as a friendly error", %{tenant: tenant, app: app} do
    stub_telegram(self(), fn
      "sendMessage", _ -> {403, %{"ok" => false, "description" => "Forbidden: bot was kicked from the group chat"}}
      _, _ -> :default
    end)

    bot = bot_fixture(tenant)
    target_fixture(tenant, bot, %{is_default: true})
    review = review_fixture(tenant, app)
    assert {:error, %ReviewRelay.UserError{de: de}} = ReviewMessages.notify_review(tenant.id, review)
    assert de =~ "Telegram kann das konfigurierte Ziel nicht erreichen"
  end

  test "API: descriptions are sanitized and getUpdates sends offset, timeout and allowed updates", %{tenant: tenant} do
    stub_telegram(self(), fn
      "sendMessage", _ -> {400, %{"ok" => false, "description" => "Bad Request:\n\u0000chat not found"}}
      _, _ -> :default
    end)

    bot = bot_fixture(tenant)

    assert {:error, %ReviewRelay.UserError{de: "Bad Request: chat not found"}} =
             API.send_message(tenant.id, bot, "1", "x")

    assert {:ok, []} = API.get_updates(tenant.id, bot, 42, 30)

    assert_received {:telegram, "getUpdates",
                     %{"offset" => 42, "timeout" => 30, "allowed_updates" => ["message", "callback_query"]}}
  end

  test "keyboards and stars" do
    assert ReviewMessages.stars(3) == "★★★☆☆"

    assert %{inline_keyboard: [_, [_, %{url: "https://apps.apple.com/app/id42"}], _]} =
             ReviewMessages.more_keyboard("r", ReviewMessages.app_store_url("42"))

    assert %{inline_keyboard: [[%{callback_data: "publish:d"}] | _]} = ReviewMessages.draft_keyboard("d")
  end
end
