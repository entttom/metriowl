defmodule ReviewRelay.Telegram.HandlerMenus do
  @moduledoc """
  Commands and overview messages of the Telegram bot (`sendHelp`, `sendMenu`, `sendStatus`, `sendPending`,
  `sendNextReview`, `sendNextDraft`, `sendApps`, `sendAppDetail`, `sendApplePending`, `sendSnoozed`,
  `showReviewDetails` and `processTelegramCommand` of src/lib/review-service.ts).
  """

  require Ash.Query
  alias ReviewRelay.Notifications.Data
  alias ReviewRelay.Reviews.{App, ReviewDraft}
  alias ReviewRelay.Telegram.{API, Handler, ReviewMessages}
  import ReviewRelay.Telegram.ReviewMessages, only: [t: 3, stars: 1]
  import ReviewRelay.Telegram.Handler, only: [send!: 3, send!: 4]

  @doc "Handles a slash command."
  def command(tenant_id, bot, message, command) do
    chat_id = message |> get_in(["chat", "id"]) |> to_string()
    from = message["from"] || %{}
    user_id = if from["id"], do: to_string(from["id"]), else: "—"
    de = ReviewMessages.german?(from)
    target = ReviewMessages.target_for_chat(tenant_id, bot.id, chat_id)
    allowed = target != nil and Handler.actor_allowed?(tenant_id, bot.id, chat_id, from["id"])
    ctx = %{tenant_id: tenant_id, bot: bot, chat_id: chat_id, from: from, de: de, target: target}

    case command do
      "/chatid" ->
        send!(
          ctx,
          chat_id,
          if(de,
            do:
              "<b>Telegram IDs</b>\nChat-ID: <code>#{API.escape(chat_id)}</code>\nDeine User-ID: <code>#{API.escape(user_id)}</code>\n\nDie Chat-ID kannst du in ReviewRelay unter Telegram → Ziel hinzufügen eintragen.",
            else:
              "<b>Telegram IDs</b>\nChat ID: <code>#{API.escape(chat_id)}</code>\nYour user ID: <code>#{API.escape(user_id)}</code>\n\nEnter the chat ID in ReviewRelay under Telegram → Add target."
          )
        )

      help when help in ["/help", "/start"] ->
        send_help(ctx, chat_id, de)

      "/menu" ->
        send_menu(ctx, chat_id, de)

      "/status" ->
        send_status(ctx, chat_id, user_id, from, de)

      overview when overview in ["/pending", "/apps"] ->
        cond do
          not allowed ->
            send!(
              ctx,
              chat_id,
              t(
                de,
                "Dieser Chat oder Benutzer ist für ReviewRelay-Aktionen nicht freigegeben.",
                "This chat or user is not authorized for ReviewRelay actions."
              )
            )

          overview == "/pending" ->
            send_pending(ctx)

          true ->
            send_apps(ctx)
        end

      _ ->
        :ok
    end

    :ok
  rescue
    error ->
      require Logger
      Logger.error("[worker] Telegram command failed: #{Exception.message(error)}")
      :ok
  end

  def send_help(ctx, chat_id, de) do
    send!(
      ctx,
      chat_id,
      if(de,
        do:
          "<b>ReviewRelay</b>\n\nNeue App-Store-Bewertungen werden als kleine Inbox hierher gesendet. Du kannst einen AI-Vorschlag erzeugen, selbst antworten, Reviews zurückstellen oder weitere Aktionen öffnen. Kein Text wird ohne ausdrückliche Freigabe veröffentlicht.\n\n/menu – Hauptmenü\n/pending – offene Vorgänge\n/apps – Apps\n/status – Status\n/chatid – Chat- und User-ID\n/help – Hilfe",
        else:
          "<b>ReviewRelay</b>\n\nNew App Store reviews arrive here as a small inbox. You can create an AI draft, write the response yourself, snooze reviews, or open more actions. Nothing is published without explicit approval.\n\n/menu – main menu\n/pending – pending work\n/apps – apps\n/status – status\n/chatid – chat and user IDs\n/help – help"
      )
    )
  end

  def send_menu(ctx, chat_id, de) do
    send!(ctx, chat_id, "<b>#{t(de, "ReviewRelay Menü", "ReviewRelay menu")}</b>", %{
      inline_keyboard: [
        [
          %{text: t(de, "Offene Reviews", "Pending reviews"), callback_data: "menu:pending"},
          %{text: t(de, "Entwürfe", "Drafts"), callback_data: "next:draft"}
        ],
        [
          %{text: "Apps", callback_data: "menu:apps"},
          %{text: "Status", callback_data: "menu:status"}
        ],
        [%{text: t(de, "Hilfe", "Help"), callback_data: "menu:help"}]
      ]
    })
  end

  def send_status(ctx, chat_id, user_id, from, de) do
    target = ReviewMessages.target_for_chat(ctx.tenant_id, ctx.bot.id, chat_id)
    allowed = target != nil and Handler.actor_allowed?(ctx.tenant_id, ctx.bot.id, chat_id, from && from["id"])
    bot_name = if ReviewMessages.present?(ctx.bot.username), do: "@#{ctx.bot.username}", else: ctx.bot.name
    yes_no = fn value -> if de, do: if(value, do: "Ja", else: "Nein"), else: if(value, do: "Yes", else: "No") end

    text =
      if de,
        do:
          "<b>ReviewRelay Status</b>\nBot: #{API.escape(bot_name)}\nChat-ID: <code>#{API.escape(chat_id)}</code>\nDeine User-ID: <code>#{API.escape(user_id)}</code>\nZiel konfiguriert: <b>#{yes_no.(target != nil)}</b>\nAktionen erlaubt: <b>#{yes_no.(allowed)}</b>",
        else:
          "<b>ReviewRelay status</b>\nBot: #{API.escape(bot_name)}\nChat ID: <code>#{API.escape(chat_id)}</code>\nYour user ID: <code>#{API.escape(user_id)}</code>\nTarget configured: <b>#{yes_no.(target != nil)}</b>\nActions allowed: <b>#{yes_no.(allowed)}</b>"

    send!(ctx, chat_id, text, %{
      inline_keyboard: [
        [%{text: t(de, "Jetzt Reviews prüfen", "Check reviews now"), callback_data: "poll:now"}],
        [
          %{text: t(de, "Offene Vorgänge", "Pending work"), callback_data: "menu:pending"},
          %{text: "Apps", callback_data: "menu:apps"}
        ]
      ]
    })
  end

  def send_pending(%{target: target, de: de} = ctx) do
    counts = ReviewMessages.pending_counts(ctx.tenant_id, target)

    text =
      if de,
        do:
          "<b>Offene Vorgänge</b>\nReviews ohne Entwurf: <b>#{counts.notified}</b>\nEntwürfe zur Freigabe: <b>#{counts.drafts}</b>\nBei Apple ausstehend: <b>#{counts.apple}</b>\nZurückgestellt: <b>#{counts.snoozed}</b>",
        else:
          "<b>Pending work</b>\nReviews without a draft: <b>#{counts.notified}</b>\nDrafts awaiting approval: <b>#{counts.drafts}</b>\nPending at Apple: <b>#{counts.apple}</b>\nSnoozed: <b>#{counts.snoozed}</b>"

    send!(ctx, ctx.chat_id, text, %{
      inline_keyboard: [
        [%{text: t(de, "Nächsten Review bearbeiten", "Handle next review"), callback_data: "next:review"}],
        [
          %{text: t(de, "Nächster Entwurf", "Next draft"), callback_data: "next:draft"},
          %{text: t(de, "Apple-Status", "Apple status"), callback_data: "pending:apple"}
        ],
        [
          %{text: t(de, "Zurückgestellt", "Snoozed"), callback_data: "pending:snoozed"},
          %{text: t(de, "Aktualisieren", "Refresh"), callback_data: "menu:pending"}
        ]
      ]
    })
  end

  def send_next_review(%{target: target, de: de} = ctx, app_id) do
    next =
      ctx.tenant_id
      |> ReviewMessages.target_reviews(target)
      |> Enum.filter(&(&1.status == "notified" and (is_nil(app_id) or &1.app_id == app_id)))
      |> Enum.sort_by(&DateTime.to_unix(&1.created_at, :microsecond))
      |> List.first()

    if next do
      ctx.tenant_id
      |> ReviewMessages.send_review_to_chat(ctx.bot, ctx.chat_id, next.id, de)
      |> Handler.ok!(:telegram)
    else
      send!(ctx, ctx.chat_id, t(de, "Keine offenen Reviews ohne Entwurf.", "No open reviews without a draft."))
    end
  end

  def send_next_draft(%{target: target, de: de} = ctx) do
    review_ids =
      ctx.tenant_id
      |> ReviewMessages.target_reviews(target)
      |> Enum.filter(&(&1.status == "draft_ready"))
      |> MapSet.new(& &1.id)

    draft =
      ReviewDraft
      |> Ash.Query.filter(status == "draft")
      |> Ash.Query.sort(created_at: :desc)
      |> Ash.read!(Data.opts(ctx.tenant_id))
      |> Enum.find(&MapSet.member?(review_ids, &1.review_id))

    if draft do
      review = Data.review(ctx.tenant_id, draft.review_id)
      app = review && Data.app(ctx.tenant_id, review.app_id)
      suffix = if app, do: " — #{API.escape(app.name)}", else: ""

      send!(
        ctx,
        ctx.chat_id,
        "<b>#{t(de, "Entwurf zur Freigabe", "Draft awaiting approval")}</b>#{suffix}\n\n#{API.escape(draft.body)}",
        ReviewMessages.draft_keyboard(draft.id, de)
      )
    else
      send!(ctx, ctx.chat_id, t(de, "Kein Entwurf wartet auf Freigabe.", "No draft is awaiting approval."))
    end
  end

  def send_apps(%{target: target, de: de} = ctx) do
    rows =
      ctx.tenant_id |> ReviewMessages.target_apps(target) |> Enum.sort_by(& &1.name) |> Enum.take(20)

    if rows == [] do
      send!(
        ctx,
        ctx.chat_id,
        t(
          de,
          "Diesem Telegram-Ziel sind derzeit keine Apps zugeordnet.",
          "No apps are currently assigned to this Telegram target."
        )
      )
    else
      send!(
        ctx,
        ctx.chat_id,
        "<b>Apps</b>\n#{t(de, "App auswählen, um offene Vorgänge zu sehen.", "Choose an app to see its pending work.")}",
        %{inline_keyboard: Enum.map(rows, &[%{text: String.slice(&1.name, 0, 50), callback_data: "app:#{&1.id}"}])}
      )
    end
  end

  def send_app_detail(%{target: target, de: de} = ctx, app_id) do
    app = Data.app(ctx.tenant_id, app_id)

    if is_nil(app) or not ReviewMessages.app_uses_target?(ctx.tenant_id, app, target) do
      raise Handler.ActionError, error: "App is not assigned to this Telegram target", context: :generic
    end

    rows = ctx.tenant_id |> ReviewMessages.target_reviews(target) |> Enum.filter(&(&1.app_id == app.id))
    count = fn status -> Enum.count(rows, &(&1.status == status)) end
    store = ReviewMessages.store_url_for_app(app)
    identifier = app.bundle_id || app.apple_id || app.google_package_name || ""

    store_row =
      if store,
        do: [
          [
            %{
              text:
                if(ReviewMessages.app_store_app?(app),
                  do: t(de, "App Store öffnen", "Open App Store"),
                  else: t(de, "Google Play öffnen", "Open Google Play")
                ),
              url: store
            }
          ]
        ],
        else: []

    send!(
      ctx,
      ctx.chat_id,
      "<b>#{API.escape(app.name)}</b>\n#{API.escape(identifier)}\n\n#{t(de, "Offene Reviews", "Open reviews")}: <b>#{count.("notified")}</b>\n#{t(de, "Entwürfe", "Drafts")}: <b>#{count.("draft_ready")}</b>\n#{t(de, "Bei Apple ausstehend", "Pending at Apple")}: <b>#{count.("pending_publish")}</b>\n#{t(de, "Zurückgestellt", "Snoozed")}: <b>#{count.("snoozed")}</b>",
      %{
        inline_keyboard:
          [[%{text: t(de, "Nächsten Review bearbeiten", "Handle next review"), callback_data: "appnext:#{app.id}"}]] ++
            store_row ++ [[%{text: "‹ Apps", callback_data: "menu:apps"}]]
      }
    )
  end

  defp app_names(tenant_id), do: App |> Ash.read!(Data.opts(tenant_id)) |> Map.new(&{&1.id, &1.name})

  def send_apple_pending(%{target: target, de: de} = ctx) do
    rows =
      ctx.tenant_id
      |> ReviewMessages.target_reviews(target)
      |> Enum.filter(&(&1.status == "pending_publish"))
      |> Enum.take(10)

    if rows == [] do
      send!(
        ctx,
        ctx.chat_id,
        t(
          de,
          "Derzeit wartet keine Antwort bei Apple auf Veröffentlichung.",
          "No response is currently waiting at Apple."
        )
      )
    else
      names = app_names(ctx.tenant_id)

      lines =
        Enum.map_join(rows, "\n", fn review ->
          "• #{API.escape(names[review.app_id] || "App")} — #{stars(review.rating)} — #{API.escape(review.published_response_state || "PENDING")}"
        end)

      send!(ctx, ctx.chat_id, "<b>#{t(de, "Bei Apple ausstehend", "Pending at Apple")}</b>\n\n#{lines}")
    end
  end

  def send_snoozed(%{target: target, de: de} = ctx) do
    rows =
      ctx.tenant_id
      |> ReviewMessages.target_reviews(target)
      |> Enum.filter(&(&1.status == "snoozed"))
      |> Enum.sort_by(&if(&1.snoozed_until, do: DateTime.to_unix(&1.snoozed_until), else: 0))
      |> Enum.take(10)

    if rows == [] do
      send!(ctx, ctx.chat_id, t(de, "Keine Reviews sind zurückgestellt.", "No reviews are snoozed."))
    else
      names = app_names(ctx.tenant_id)

      lines =
        Enum.map_join(rows, "\n", fn review ->
          "• #{API.escape(names[review.app_id] || "App")} — #{stars(review.rating)} — #{ReviewMessages.local_datetime(review.snoozed_until, de)}"
        end)

      send!(ctx, ctx.chat_id, "<b>#{t(de, "Zurückgestellt", "Snoozed")}</b>\n\n#{lines}")
    end
  end

  def show_review_details(%{de: de} = ctx, review_id) do
    review = Data.review(ctx.tenant_id, review_id)
    if is_nil(review), do: raise(Handler.ActionError, error: "Review not found", context: :generic)
    app = Data.app(ctx.tenant_id, review.app_id)
    created = ReviewMessages.local_datetime(review.apple_created_at, de)

    send!(
      ctx,
      ctx.chat_id,
      "<b>#{t(de, "Review-Details", "Review details")}</b>\nApp: #{API.escape((app && app.name) || "—")}\n#{t(de, "Bewertung", "Rating")}: #{stars(review.rating)}\n#{t(de, "Land/Region", "Territory")}: #{API.escape(review.territory || "—")}\n#{t(de, "Autor", "Reviewer")}: #{API.escape(review.reviewer_nickname || "—")}\n#{t(de, "Datum", "Date")}: #{API.escape(created)}\nStatus: <code>#{API.escape(review.status)}</code>"
    )
  end
end
