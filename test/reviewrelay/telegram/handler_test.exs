defmodule ReviewRelay.Telegram.HandlerTest do
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.Fixtures.NotificationsTelegram
  require Ash.Query

  alias ReviewRelay.Accounts.AuditLog
  alias ReviewRelay.Notifications.{ApprovalPolicy, Data, Notification}
  alias ReviewRelay.Reviews.{ReviewDelivery, ReviewDraft}
  alias ReviewRelay.Telegram.Handler

  setup do
    tenant = TestTenants.a()
    bot = bot_fixture(tenant)
    target = target_fixture(tenant, bot, %{is_default: true})
    app = app_fixture(tenant)
    admin = user_fixture(tenant, %{role: "admin", telegram_user_id: "900"})
    stub_telegram()
    fake_contracts()
    %{tenant: tenant, bot: bot, target: target, app: app, admin: admin, chat: String.to_integer(target.chat_id)}
  end

  defp audits(tenant, event) do
    AuditLog |> Ash.Query.filter(event == ^event) |> Ash.read!(Data.opts(tenant.id))
  end

  defp draft_fixture(tenant, review, attrs \\ %{}) do
    create!(
      tenant,
      ReviewDraft,
      Map.merge(%{review_id: review.id, body: "Danke für dein Feedback!", status: "draft"}, attrs)
    )
  end

  describe "commands" do
    test "/chatid answers with chat and user id (German)", %{tenant: tenant, bot: bot, chat: chat} do
      Handler.process(tenant.id, bot, message_update(chat, 900, "/chatid@reviewrelay_test_bot"))
      assert_received {:telegram, "sendMessage", %{"text" => text, "parse_mode" => "HTML"}}
      assert text =~ "Chat-ID: <code>#{chat}</code>"
      assert text =~ "Deine User-ID: <code>900</code>"
    end

    test "/help in English and /status shows target and permission", %{tenant: tenant, bot: bot, chat: chat} do
      Handler.process(tenant.id, bot, message_update(chat, 900, "/help", lang: "en"))
      assert_received {:telegram, "sendMessage", %{"text" => help}}
      assert help =~ "New App Store reviews arrive here"

      Handler.process(tenant.id, bot, message_update(chat, 900, "/status"))
      assert_received {:telegram, "sendMessage", %{"text" => status, "reply_markup" => %{"inline_keyboard" => _}}}
      assert status =~ "Ziel konfiguriert: <b>Ja</b>"
      assert status =~ "Aktionen erlaubt: <b>Ja</b>"
    end

    test "/pending in a chat that is no target is refused", %{tenant: tenant, bot: bot} do
      Handler.process(tenant.id, bot, message_update(-1, 900, "/pending"))
      assert_received {:telegram, "sendMessage", %{"text" => text}}
      assert text =~ "nicht freigegeben"
    end

    test "/pending counts the target's reviews", %{tenant: tenant, bot: bot, app: app, chat: chat} do
      review_fixture(tenant, app, %{status: "notified"})
      review_fixture(tenant, app, %{status: "snoozed"})
      Handler.process(tenant.id, bot, message_update(chat, 900, "/pending"))
      assert_received {:telegram, "sendMessage", %{"text" => text}}
      assert text =~ "Reviews ohne Entwurf: <b>1</b>"
      assert text =~ "Zurückgestellt: <b>1</b>"
    end
  end

  describe "callbacks" do
    test "snooze 1h sets status and snoozed_until, edits the message and audits", %{
      tenant: tenant,
      bot: bot,
      app: app,
      chat: chat
    } do
      review = review_fixture(tenant, app, %{status: "notified"})
      Handler.process(tenant.id, bot, callback_update(chat, 900, "sn1h:#{review.id}"))

      snoozed = Data.review(tenant.id, review.id)
      assert snoozed.status == "snoozed"
      assert DateTime.diff(snoozed.snoozed_until, DateTime.utc_now()) in 3590..3600
      assert_received {:telegram, "editMessageText", %{"text" => text}}
      assert text =~ "Zurückgestellt bis"
      assert_received {:telegram, "answerCallbackQuery", %{"text" => "Zurückgestellt"}}
      assert [%{actor: "telegram:900"}] = audits(tenant, "review.snoozed")
    end

    test "ignore and unknown action", %{tenant: tenant, bot: bot, app: app, chat: chat} do
      review = review_fixture(tenant, app, %{status: "notified"})
      Handler.process(tenant.id, bot, callback_update(chat, 900, "ignore:#{review.id}"))
      assert Data.review(tenant.id, review.id).status == "ignored"

      Handler.process(tenant.id, bot, callback_update(chat, 900, "nope"))
      assert_received {:telegram, "answerCallbackQuery", %{"text" => "Unbekannte Aktion"}}
    end

    test "unauthorized chat members get 'Nicht berechtigt'", %{
      tenant: tenant,
      bot: bot,
      target: target,
      app: app,
      chat: chat
    } do
      Data.update!(tenant.id, target, %{allowed_user_ids: "1"})
      review = review_fixture(tenant, app)
      Handler.process(tenant.id, bot, callback_update(chat, 900, "ignore:#{review.id}"))
      assert_received {:telegram, "answerCallbackQuery", %{"text" => "Nicht berechtigt"}}
      assert Data.review(tenant.id, review.id).status == review.status
    end

    test "draft: generates an AI draft, sends it with draft buttons and records the message", %{
      tenant: tenant,
      bot: bot,
      app: app,
      chat: chat,
      admin: admin
    } do
      review = review_fixture(tenant, app, %{status: "notified"})
      Handler.process(tenant.id, bot, callback_update(chat, 900, "draft:#{review.id}"))

      assert_received {:generate, _, _}

      assert_received {:telegram, "sendMessage",
                       %{"text" => text, "reply_markup" => %{"inline_keyboard" => [[publish] | _]}}}

      assert text =~ "AI-Vorschlag"
      [draft] = ReviewDraft |> Ash.Query.filter(review_id == ^review.id) |> Ash.read!(Data.opts(tenant.id))
      assert publish["callback_data"] == "publish:#{draft.id}"
      assert draft.telegram_chat_id == to_string(chat)
      assert Data.review(tenant.id, review.id).status == "draft_ready"
      # TS audit(): actor "telegram" inside the update context becomes telegram:<id> plus the linked user
      assert [audit] = audits(tenant, "review.draft_created")
      assert audit.actor == "telegram:900"
      assert audit.user_id == admin.id
      assert draft.created_by_user_id == admin.id
    end

    test "discard sets the draft discarded and the review back to notified", %{
      tenant: tenant,
      bot: bot,
      app: app,
      chat: chat
    } do
      review = review_fixture(tenant, app, %{status: "draft_ready"})
      draft = draft_fixture(tenant, review)
      Handler.process(tenant.id, bot, callback_update(chat, 900, "discard:#{draft.id}"))
      assert Data.draft(tenant.id, draft.id).status == "discarded"
      assert Data.review(tenant.id, review.id).status == "notified"
    end

    test "publish happy path: quality gate, publish, review published, audit review.submitted", %{
      tenant: tenant,
      bot: bot,
      app: app,
      chat: chat
    } do
      review = review_fixture(tenant, app, %{status: "draft_ready"})
      draft = draft_fixture(tenant, review)
      Handler.process(tenant.id, bot, callback_update(chat, 900, "publish:#{draft.id}"))

      assert_received {:publish, nil, review_id, draft_id, opts}
      assert {review_id, draft_id} == {review.id, draft.id}
      assert opts[:skip_quality_gate] and opts[:source] == "telegram"
      assert_received {:telegram, "answerCallbackQuery", %{"text" => "Veröffentlicht"}}
    end

    test "publish through the real Publishing path (mocked App Store): one update, one review.submitted audit", %{
      tenant: tenant,
      bot: bot,
      chat: chat
    } do
      ReviewRelay.Notifications.Ext.put_override(ReviewRelay.Reviews.Publishing, ReviewRelay.Reviews.Publishing)

      stub_telegram(self(), fn
        "customerReviewResponses", _ ->
          {201, %{data: %{id: "apple-resp-1", attributes: %{state: "PENDING_PUBLISH"}}}}

        _, _ ->
          :default
      end)

      app = ReviewRelay.ReviewsFixtures.apple_app_fixture(tenant)
      review = review_fixture(tenant, app, %{status: "draft_ready", snoozed_until: DateTime.utc_now()})
      draft = draft_fixture(tenant, review)
      Handler.process(tenant.id, bot, callback_update(chat, 900, "publish:#{draft.id}"))

      assert_received {:telegram, "customerReviewResponses", _}
      assert Data.draft(tenant.id, draft.id).status == "submitted"
      published = Data.review(tenant.id, review.id)
      assert published.status == "pending_publish"
      assert published.published_response_state == "PENDING_PUBLISH"
      assert published.published_response_id == "apple-resp-1"
      assert published.snoozed_until == nil
      assert_received {:telegram, "editMessageText", %{"text" => text}}
      assert text =~ "(PENDING_PUBLISH)"
      assert_received {:telegram, "answerCallbackQuery", %{"text" => "An Apple gesendet"}}
      assert [audit] = audits(tenant, "review.submitted")
      assert Jason.decode!(audit.detail) == %{"appleResponseId" => "apple-resp-1", "appleState" => "PENDING_PUBLISH"}
      assert audit.actor == "telegram:900"
    end

    test "publish of a stale draft asks for a new draft and publishes nothing", %{
      tenant: tenant,
      bot: bot,
      app: app,
      chat: chat
    } do
      fake_contracts(%{stale: :review_edited})
      review = review_fixture(tenant, app, %{status: "draft_ready"})
      draft = draft_fixture(tenant, review)
      Handler.process(tenant.id, bot, callback_update(chat, 900, "publish:#{draft.id}"))

      refute_received {:publish, _, _, _, _}
      assert_received {:telegram, "answerCallbackQuery", %{"text" => "Entwurf veraltet – bitte neu erstellen"}}
      assert_received {:telegram, "sendMessage", %{"text" => text}}
      assert text =~ "vom Verfasser geändert"
    end

    test "publish blocked by the quality gate reports it in the chat", %{tenant: tenant, bot: bot, app: app, chat: chat} do
      fake_contracts(%{gate: "block"})
      review = review_fixture(tenant, app, %{status: "draft_ready"})
      draft = draft_fixture(tenant, review)
      Handler.process(tenant.id, bot, callback_update(chat, 900, "publish:#{draft.id}"))

      refute_received {:publish, _, _, _, _}
      assert_received {:telegram, "answerCallbackQuery", %{"text" => "Aktion fehlgeschlagen – Details im Chat"}}
      assert_received {:telegram, "sendMessage", %{"text" => text}}
      assert text =~ "Quality Gate hat die Veröffentlichung blockiert"
    end

    test "publish by a linked editor under an admin-approval policy submits for approval", %{
      tenant: tenant,
      bot: bot,
      app: app,
      admin: admin,
      chat: chat
    } do
      editor = user_fixture(tenant, %{role: "editor", telegram_user_id: "901"})
      create!(tenant, ApprovalPolicy, %{name: "Alle", require_admin: true, priority_order: 1})
      review = review_fixture(tenant, app, %{status: "draft_ready", assigned_user_id: editor.id})
      draft = draft_fixture(tenant, review)
      Handler.process(tenant.id, bot, callback_update(chat, 901, "publish:#{draft.id}"))

      refute_received {:publish, _, _, _, _}
      assert Data.draft(tenant.id, draft.id).status == "awaiting_approval"
      assert Data.draft(tenant.id, draft.id).approval_requested_by_user_id == editor.id
      assert Data.review(tenant.id, review.id).status == "awaiting_approval"
      assert_received {:telegram, "answerCallbackQuery", %{"text" => "Zur Freigabe eingereicht"}}

      assert [%{type: "approval_required"}] =
               Notification |> Ash.Query.filter(user_id == ^admin.id) |> Ash.read!(Data.opts(tenant.id))

      assert [_] = audits(tenant, "review.approval_requested")
    end

    test "poll:now runs a poll and answers with the pending overview", %{tenant: tenant, bot: bot, chat: chat} do
      Handler.process(tenant.id, bot, callback_update(chat, 900, "poll:now"))
      assert_received {:poll_tenant, tenant_id}
      assert tenant_id == tenant.id
      assert_received {:telegram, "sendMessage", %{"text" => text}}
      assert text =~ "Offene Vorgänge"
    end
  end

  describe "text replies" do
    test "reply to a manual-input prompt becomes a manual draft preview", %{
      tenant: tenant,
      bot: bot,
      app: app,
      chat: chat
    } do
      review = review_fixture(tenant, app, %{status: "notified"})

      prompt =
        draft_fixture(tenant, review, %{
          status: "manual_input",
          human_instruction: "manual-input",
          body: "",
          telegram_chat_id: to_string(chat),
          telegram_message_id: "321"
        })

      Handler.process(tenant.id, bot, message_update(chat, 900, "Vielen Dank, wir kümmern uns!", reply_to: 321))

      assert Data.draft(tenant.id, prompt.id).status == "consumed"
      assert_received {:telegram, "sendMessage", %{"text" => text}}
      assert text =~ "Antwortvorschau"

      [manual] =
        ReviewDraft
        |> Ash.Query.filter(review_id == ^review.id and status == "draft")
        |> Ash.read!(Data.opts(tenant.id))

      assert manual.body == "Vielen Dank, wir kümmern uns!"
      assert manual.human_instruction == "manual"
      assert Data.review(tenant.id, review.id).status == "draft_ready"
    end

    test "reply to a review message creates an AI draft with the instruction", %{
      tenant: tenant,
      bot: bot,
      target: target,
      app: app,
      chat: chat
    } do
      review = review_fixture(tenant, app, %{status: "notified"})

      create!(tenant, ReviewDelivery, %{
        review_id: review.id,
        target_id: target.id,
        telegram_message_id: "88",
        telegram_chat_id: target.chat_id
      })

      Handler.process(tenant.id, bot, message_update(chat, 900, "Bitte auf Englisch", reply_to: 88))
      assert_received {:generate, review_id, opts}
      assert review_id == review.id
      assert opts[:instruction] == "Bitte auf Englisch"
    end
  end
end
