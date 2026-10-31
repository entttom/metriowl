defmodule ReviewRelay.Telegram.AccessTest do
  use ReviewRelay.DataCase, async: true

  import ReviewRelay.Fixtures.NotificationsTelegram
  require Ash.Query

  alias ReviewRelay.Notifications.{Data, Notification}
  alias ReviewRelay.Telegram.Access

  setup do
    tenant = TestTenants.a()
    bot = bot_fixture(tenant)
    target = target_fixture(tenant, bot)
    app = app_fixture(tenant)
    %{tenant: tenant, bot: bot, target: target, app: app}
  end

  defp chat(target), do: String.to_integer(target.chat_id)

  test "authorizeTelegramUpdate: chat that is no active target is rejected", %{tenant: tenant, bot: bot, app: app} do
    review = review_fixture(tenant, app)
    admin = user_fixture(tenant, %{role: "admin", telegram_user_id: "500"})
    _ = admin

    assert %{allowed: false, reason: reason} =
             Access.authorize_update(tenant.id, bot.id, callback_update(-999, 500, "draft:#{review.id}"))

    assert reason =~ "nicht als aktives Ziel"
  end

  test "authorizeTelegramUpdate: disabled target and allowed user ids", %{
    tenant: tenant,
    bot: bot,
    target: target,
    app: app
  } do
    review = review_fixture(tenant, app)
    user_fixture(tenant, %{role: "admin", telegram_user_id: "501"})
    Data.update!(tenant.id, target, %{allowed_user_ids: "777, 888"})

    assert %{allowed: false, reason: reason} =
             Access.authorize_update(tenant.id, bot.id, callback_update(chat(target), 501, "draft:#{review.id}"))

    assert reason =~ "nicht freigegeben"

    Data.update!(tenant.id, Data.reload(tenant.id, target), %{allowed_user_ids: nil, enabled: false})

    assert %{allowed: false} =
             Access.authorize_update(tenant.id, bot.id, callback_update(chat(target), 501, "draft:#{review.id}"))
  end

  test "unlinked Telegram users are rejected once the tenant has users", %{
    tenant: tenant,
    bot: bot,
    target: target,
    app: app
  } do
    review = review_fixture(tenant, app)

    assert %{allowed: false, reason: reason} =
             Access.authorize_update(tenant.id, bot.id, callback_update(chat(target), 4242, "draft:#{review.id}"))

    assert reason =~ "keinem ReviewRelay-Benutzer zugeordnet"
  end

  test "viewer cannot work on reviews but may read details", %{tenant: tenant, bot: bot, target: target, app: app} do
    review = review_fixture(tenant, app)
    user_fixture(tenant, %{role: "viewer", telegram_user_id: "502"})

    assert %{allowed: false, reason: reason} =
             Access.authorize_update(tenant.id, bot.id, callback_update(chat(target), 502, "draft:#{review.id}"))

    assert reason =~ "Leser"

    assert %{allowed: true} =
             Access.authorize_update(tenant.id, bot.id, callback_update(chat(target), 502, "details:#{review.id}"))
  end

  test "editor working on an unassigned review claims it and gets an assignment notification", %{
    tenant: tenant,
    bot: bot,
    target: target,
    app: app
  } do
    review = review_fixture(tenant, app)
    editor = user_fixture(tenant, %{role: "editor", telegram_user_id: "503"})

    assert %{allowed: true} =
             Access.authorize_update(tenant.id, bot.id, callback_update(chat(target), 503, "snooze:#{review.id}"))

    claimed = Data.review(tenant.id, review.id)
    assert claimed.assigned_user_id == editor.id
    assert claimed.edit_version == review.edit_version + 1

    assert [%{type: "assigned"}] =
             Notification |> Ash.Query.filter(user_id == ^editor.id) |> Ash.read!(Data.opts(tenant.id))
  end

  test "another editor's review and awaiting approval are locked for editors", %{
    tenant: tenant,
    bot: bot,
    target: target,
    app: app
  } do
    other = user_fixture(tenant, %{role: "editor"})
    user_fixture(tenant, %{role: "editor", telegram_user_id: "504"})
    assigned = review_fixture(tenant, app, %{assigned_user_id: other.id})
    waiting = review_fixture(tenant, app, %{status: "awaiting_approval"})

    assert %{allowed: false, reason: r1} =
             Access.authorize_update(tenant.id, bot.id, callback_update(chat(target), 504, "draft:#{assigned.id}"))

    assert r1 =~ "anderen Bearbeiter"

    assert %{allowed: false, reason: r2} =
             Access.authorize_update(tenant.id, bot.id, callback_update(chat(target), 504, "draft:#{waiting.id}"))

    assert r2 =~ "Admin-Freigabe"
  end

  test "debug and poll callbacks are admin-only", %{tenant: tenant, bot: bot, target: target} do
    user_fixture(tenant, %{role: "editor", telegram_user_id: "505"})
    user_fixture(tenant, %{role: "admin", telegram_user_id: "506"})

    assert %{allowed: false, reason: reason} =
             Access.authorize_update(tenant.id, bot.id, callback_update(chat(target), 505, "debug:ping"))

    assert reason =~ "nur für ReviewRelay-Admins"
    assert %{allowed: true} = Access.authorize_update(tenant.id, bot.id, callback_update(chat(target), 506, "poll:now"))
  end

  test "overview is not available for users with restricted app access", %{tenant: tenant, bot: bot, target: target} do
    user_fixture(tenant, %{role: "editor", access_all_apps: false, telegram_user_id: "507"})

    assert %{allowed: false, reason: reason} =
             Access.authorize_update(
               tenant.id,
               bot.id,
               message_update(chat(target), 507, "/pending@reviewrelay_test_bot")
             )

    assert reason =~ "Sammelansicht"
    assert %{allowed: true} = Access.authorize_update(tenant.id, bot.id, message_update(chat(target), 507, "/help"))
  end

  test "reply to a review message needs work permission", %{tenant: tenant, bot: bot, target: target, app: app} do
    review = review_fixture(tenant, app)
    user_fixture(tenant, %{role: "viewer", telegram_user_id: "508"})

    create!(tenant, ReviewRelay.Reviews.ReviewDelivery, %{
      review_id: review.id,
      target_id: target.id,
      telegram_message_id: "55",
      telegram_chat_id: target.chat_id
    })

    assert %{allowed: false} =
             Access.authorize_update(tenant.id, bot.id, message_update(chat(target), 508, "bitte kürzer", reply_to: 55))
  end

  test "cross-tenant: a target of tenant B never authorizes updates for tenant A", %{tenant: tenant, bot: bot} do
    tenant_b = TestTenants.b()
    bot_b = bot_fixture(tenant_b)
    target_b = target_fixture(tenant_b, bot_b)
    user_fixture(tenant, %{role: "admin", telegram_user_id: "509"})

    assert %{allowed: false} =
             Access.authorize_update(tenant.id, bot.id, callback_update(chat(target_b), 509, "menu:pending"))

    assert %{allowed: false} =
             Access.authorize_update(tenant.id, bot_b.id, callback_update(chat(target_b), 509, "menu:pending"))
  end
end
