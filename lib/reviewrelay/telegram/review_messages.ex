defmodule ReviewRelay.Telegram.ReviewMessages do
  @moduledoc """
  Review messages and keyboards of the Telegram bot (port of the message helpers and `notifyReview` of
  src/lib/review-service.ts).

  A review is sent to the target of its app (`apps.telegram_target_id`, if enabled) or else to the enabled default
  target. Every sent review message is recorded in `review_deliveries`, so replies to it can be mapped back.
  """

  require Ash.Query
  alias ReviewRelay.Notifications.{Data, Feedback, TelegramBot, TelegramTarget}
  alias ReviewRelay.Reviews.{App, Review, ReviewDelivery}
  alias ReviewRelay.Telegram.API
  alias ReviewRelay.UserError

  @no_target "Kein Telegram-Ziel konfiguriert. Bitte der App ein Ziel zuweisen oder ein Standardziel festlegen."

  # ------------------------------------------------------------------------------------------- texts

  @doc "German text when `de`, else English."
  def t(true, german, _english), do: german
  def t(_, _german, english), do: english

  @doc "True for Telegram users whose language starts with \"de\"."
  def german?(from), do: from |> field("language_code") |> to_string() |> String.downcase() |> String.starts_with?("de")

  @doc "★★★☆☆"
  def stars(rating) do
    rating = rating || 0
    String.duplicate("★", rating |> max(0) |> min(5)) <> String.duplicate("☆", max(0, 5 - rating))
  end

  @doc "Review message (HTML)."
  def review_message(app_name, review, de \\ true) do
    [
      "<b>#{API.escape(app_name)}</b> — #{stars(review.rating)}",
      present(review.territory, &"🌍 #{API.escape(&1)}"),
      present(review.title, &"<b>#{API.escape(&1)}</b>"),
      API.escape(
        if(present?(review.body), do: review.body, else: t(de, "(Kein Bewertungstext)", "(No written review)"))
      ),
      present(review.reviewer_nickname, &"👤 #{API.escape(&1)}"),
      "",
      t(
        de,
        "AI-Vorschlag erstellen, direkt antworten oder später bearbeiten.",
        "Create an AI draft, reply directly, or handle it later."
      )
    ]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join("\n")
  end

  defp button(text, data), do: %{text: text, callback_data: data}

  def review_keyboard(review_id, de \\ true) do
    %{
      inline_keyboard: [
        [
          button(t(de, "✨ AI-Vorschlag", "✨ AI draft"), "draft:#{review_id}"),
          button(t(de, "✍️ Antworten", "✍️ Reply"), "manual:#{review_id}")
        ],
        [
          button(t(de, "🕒 Später", "🕒 Later"), "snooze:#{review_id}"),
          button(t(de, "Mehr …", "More …"), "more:#{review_id}")
        ]
      ]
    }
  end

  def more_keyboard(review_id, store_url, de \\ true) do
    open = if store_url, do: [%{text: t(de, "App öffnen", "Open app"), url: store_url}], else: []

    %{
      inline_keyboard: [
        [
          button(t(de, "🌐 Übersetzen", "🌐 Translate"), "translate:#{review_id}"),
          button("Details", "details:#{review_id}")
        ],
        [button(t(de, "🚫 Ignorieren", "🚫 Ignore"), "ignore:#{review_id}") | open],
        [button(t(de, "‹ Zurück", "‹ Back"), "backreview:#{review_id}")]
      ]
    }
  end

  def snooze_keyboard(review_id, de \\ true) do
    %{
      inline_keyboard: [
        [
          button(t(de, "1 Stunde", "1 hour"), "sn1h:#{review_id}"),
          button(t(de, "4 Stunden", "4 hours"), "sn4h:#{review_id}")
        ],
        [
          button(t(de, "Morgen", "Tomorrow"), "sn1d:#{review_id}"),
          button(t(de, "3 Tage", "3 days"), "sn3d:#{review_id}")
        ],
        [button(t(de, "‹ Zurück", "‹ Back"), "backreview:#{review_id}")]
      ]
    }
  end

  def draft_keyboard(draft_id, de \\ true) do
    %{
      inline_keyboard: [
        [button(t(de, "✅ Freigeben & veröffentlichen", "✅ Approve & publish"), "publish:#{draft_id}")],
        [
          button(t(de, "Kürzer", "Shorter"), "shorter:#{draft_id}"),
          button(t(de, "Freundlicher", "Friendlier"), "friendly:#{draft_id}"),
          button(t(de, "🔄 Neu", "🔄 New"), "regen:#{draft_id}")
        ],
        [
          button(t(de, "✍️ Bearbeiten", "✍️ Edit"), "edit:#{draft_id}"),
          button(t(de, "❌ Verwerfen", "❌ Discard"), "discard:#{draft_id}")
        ]
      ]
    }
  end

  # ------------------------------------------------------------------------------------------- stores

  @doc "Public App Store page."
  def app_store_url(apple_id) when is_binary(apple_id) and apple_id != "",
    do: "https://apps.apple.com/app/id#{URI.encode_www_form(apple_id)}"

  def app_store_url(_), do: nil

  @doc "Public Google Play page."
  def google_play_url(package) when is_binary(package) and package != "",
    do: "https://play.google.com/store/apps/details?id=#{URI.encode_www_form(package)}"

  def google_play_url(_), do: nil

  @doc "Store page matching a review source, falling back to the store the app is listed in."
  def store_url_for_app(app, source \\ nil) do
    play = google_play_url(app.google_package_name)
    apple = app_store_url(app.apple_id)
    if source == "google_play", do: play || apple, else: apple || play
  end

  def app_store_app?(app), do: present?(app.connection_id) and present?(app.apple_id)

  # ------------------------------------------------------------------------------------------- targets

  @doc "Enabled target by id."
  def enabled_target(tenant_id, target_id) do
    case Data.get(TelegramTarget, tenant_id, target_id) do
      %{enabled: true} = target -> target
      _ -> nil
    end
  end

  @doc "Target of a bot for a chat id (any state)."
  def target_for_chat(tenant_id, bot_id, chat_id) do
    chat_id = to_string(chat_id)

    TelegramTarget
    |> Ash.Query.filter(bot_id == ^bot_id and chat_id == ^chat_id)
    |> Ash.read_one!(Data.opts(tenant_id))
  end

  @doc "The app's target, else the enabled default target."
  def resolve_target(tenant_id, app) do
    (present?(app.telegram_target_id) && enabled_target(tenant_id, app.telegram_target_id)) ||
      default_target(tenant_id)
  end

  defp default_target(tenant_id) do
    TelegramTarget
    |> Ash.Query.filter(is_default == true and enabled == true)
    |> Ash.Query.limit(1)
    |> Ash.read_one!(Data.opts(tenant_id))
  end

  @doc "True when the app delivers to this target."
  def app_uses_target?(tenant_id, app, target) do
    explicit = present?(app.telegram_target_id) && enabled_target(tenant_id, app.telegram_target_id)

    if explicit, do: explicit.id == target.id, else: target.is_default == true and target.enabled == true
  end

  def target_apps(tenant_id, target) do
    App |> Ash.read!(Data.opts(tenant_id)) |> Enum.filter(&app_uses_target?(tenant_id, &1, target))
  end

  def target_reviews(tenant_id, target) do
    case tenant_id |> target_apps(target) |> Enum.map(& &1.id) do
      [] -> []
      ids -> Review |> Ash.Query.filter(app_id in ^ids) |> Ash.read!(Data.opts(tenant_id))
    end
  end

  def pending_counts(tenant_id, target) do
    rows = target_reviews(tenant_id, target)
    count = fn status -> Enum.count(rows, &(&1.status == status)) end

    %{
      notified: count.("notified"),
      drafts: count.("draft_ready"),
      apple: count.("pending_publish"),
      snoozed: count.("snoozed")
    }
  end

  @doc "Bot of a target."
  def bot_for_target(tenant_id, target), do: Data.get(TelegramBot, tenant_id, target.bot_id)

  # ------------------------------------------------------------------------------------------- sending

  defp record_delivery(tenant_id, review, target, sent) do
    Data.create!(tenant_id, ReviewDelivery, %{
      review_id: review.id,
      target_id: target.id,
      telegram_message_id: to_string(sent["message_id"]),
      telegram_chat_id: to_string(get_in(sent, ["chat", "id"]))
    })
  end

  @doc "Sends a review of this bot's target chat into the chat (\"next review\"). Returns `{:ok, sent}`."
  def send_review_to_chat(tenant_id, bot, chat_id, review_id, de) do
    target = target_for_chat(tenant_id, bot.id, chat_id)
    review = Data.review(tenant_id, review_id)
    app = review && Data.app(tenant_id, review.app_id)

    cond do
      is_nil(target) or not target.enabled ->
        {:error, UserError.new("Telegram target not found", "Telegram target not found")}

      is_nil(review) ->
        {:error, UserError.new("Review not found", "Review not found")}

      is_nil(app) or not app_uses_target?(tenant_id, app, target) ->
        {:error,
         UserError.new(
           "Review is not assigned to this Telegram target",
           "Review is not assigned to this Telegram target"
         )}

      true ->
        with {:ok, sent} <-
               API.send_message(
                 tenant_id,
                 bot,
                 chat_id,
                 review_message(app.name, review, de),
                 review_keyboard(review.id, de)
               ) do
          record_delivery(tenant_id, review, target, sent)
          {:ok, sent}
        end
    end
  end

  @doc """
  Sends a newly polled review to its Telegram target (`notifyReview`). Without a target the review stays `new` with
  an explanatory error. Returns `:ok` or `{:error, %ReviewRelay.UserError{}}` when Telegram refused the message.
  """
  def notify_review(tenant_id, review_or_id) do
    review =
      if is_binary(review_or_id), do: Data.review(tenant_id, review_or_id), else: Data.reload(tenant_id, review_or_id)

    app = review && Data.app(tenant_id, review.app_id)

    cond do
      is_nil(review) ->
        {:error, UserError.new("Review nicht gefunden.", "Review not found.")}

      is_nil(app) ->
        {:error, UserError.new("App nicht gefunden.", "App not found.")}

      true ->
        case resolve_target(tenant_id, app) do
          nil ->
            Data.update!(tenant_id, review, %{status: "new", snoozed_until: nil, error: @no_target})
            :ok

          target ->
            send_to_target(tenant_id, review, app, target)
        end
    end
  end

  defp send_to_target(tenant_id, review, app, target) do
    result =
      case bot_for_target(tenant_id, target) do
        nil ->
          {:error, UserError.new("Telegram bot not found", "Telegram bot not found")}

        # Disabled bots send no messages (and are not polled, so the buttons of the message would not work).
        %{enabled: false} = bot ->
          {:disabled_bot, bot}

        bot ->
          API.send_message(
            tenant_id,
            bot,
            target.chat_id,
            review_message(app.name, review, true),
            review_keyboard(review.id, true)
          )
      end

    case result do
      {:ok, sent} ->
        record_delivery(tenant_id, review, target, sent)
        Data.update!(tenant_id, review, %{status: "notified", snoozed_until: nil, error: nil})

        ReviewRelay.Audit.log(tenant_id, "review.notified",
          entity_type: "review",
          entity_id: review.id,
          actor: "worker",
          detail: %{targetId: target.id}
        )

        :ok

      # Like a missing target: the review stays new with a hint instead of being marked as failed.
      {:disabled_bot, bot} ->
        Data.update!(tenant_id, review, %{
          status: "new",
          snoozed_until: nil,
          error:
            "Der Telegram-Bot „#{bot.name}“ des Ziels „#{target.name}“ ist deaktiviert. Bitte den Bot aktivieren oder der App ein anderes Ziel zuweisen."
        })

        :ok

      {:error, error} ->
        %{message: message, detail: detail} =
          Feedback.friendly(ReviewRelay.Telegram.Handler.telegram_error(error), :telegram)

        text = fn locale ->
          Enum.join(
            Enum.reject(
              [message && UserError.localized(message, locale), detail && UserError.localized(detail, locale)],
              &is_nil/1
            ),
            " "
          )
        end

        {:error, UserError.new(text.("de"), text.("en"))}
    end
  end

  # ------------------------------------------------------------------------------------------- helpers

  @doc "Formats a timestamp like `toLocaleString(de-AT | en-GB)` in UTC."
  def local_datetime(nil, _de), do: "—"

  def local_datetime(%DateTime{} = dt, de) do
    pad = &String.pad_leading(Integer.to_string(&1), 2, "0")
    sep = if de, do: ".", else: "/"
    "#{pad.(dt.day)}#{sep}#{pad.(dt.month)}#{sep}#{dt.year}, #{pad.(dt.hour)}:#{pad.(dt.minute)}:#{pad.(dt.second)}"
  end

  @doc "Field of a decoded Telegram JSON map (string keys)."
  def field(nil, _key), do: nil
  def field(map, key) when is_map(map), do: Map.get(map, key)
  def field(_, _), do: nil

  def present?(value), do: is_binary(value) and value != ""
  defp present(value, fun), do: if(present?(value), do: fun.(value))
end
