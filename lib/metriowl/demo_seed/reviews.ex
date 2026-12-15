defmodule MetriOwl.DemoSeed.Reviews do
  @moduledoc """
  Reviews of the demo seed and everything attached to a single review: about 200 reviews over the last 90 days
  (planted clusters for incidents, spam, rating-only Google Play reviews), every work status, assignments, SLA
  times, labels, drafts (every draft status, approvals), notes with @mentions, escalations, revisions (edited
  reviews), translations, inbox actions and publish attempts. Port of steps 5–6 of `src/scripts/demo-seed.ts`.
  """

  import Ecto.Query, only: [from: 2]

  alias MetriOwl.DemoSeed.{Content, Rand}
  alias MetriOwl.Repo

  @day 86_400
  @hour 3_600

  # Devices of Google Play reviews (no random draw, so the rest of the demo data stays the same).
  @android_devices [
    "Google Pixel 8 · Android 14",
    "Samsung Galaxy S23 · Android 14",
    "Samsung Galaxy A54 · Android 13",
    "Xiaomi Redmi Note 12 · Android 13",
    "OnePlus 11 · Android 14"
  ]

  # ------------------------------------------------------------------------------------------------ generation

  @doc "Generates the review set (maps with seed-only keys such as `:topic`, `:cluster`, `:labels`), oldest first."
  def generate(ctx) do
    apps = Content.apps()
    by_key = Map.new(apps, &{&1.key, &1})
    weights = Enum.map(apps, &{&1, &1.weight})

    random =
      for _ <- 1..182 do
        app = Rand.weighted(weights)
        age = if Rand.chance(0.35), do: Rand.float() * 14, else: Rand.float() * 90
        make(ctx, app, age_days: max(0.05, age))
      end

    pulse_crash =
      for i <- 0..5 do
        make(ctx, by_key.pulse,
          platform: "IOS",
          age_days: 0.2 + i * 0.9,
          rating: if(rem(i, 3) == 0, do: 2, else: 1),
          topic: "crash",
          lang: if(rem(i, 2) == 1, do: "en", else: "de"),
          cluster: "pulse-crash-4.0.0",
          version: "4.0.0",
          labels: ["crash"]
        )
      end

    cook_login =
      for i <- 0..3 do
        make(ctx, by_key.cook,
          platform: "ANDROID",
          age_days: 0.5 + i * 1.1,
          rating: if(i == 2, do: 2, else: 1),
          topic: "login",
          lang: "de",
          cluster: "cook-login-5.2.1",
          version: "5.2.1",
          labels: ["login"]
        )
      end

    budget_sync =
      for i <- 0..2 do
        make(ctx, by_key.budget,
          platform: "ANDROID",
          age_days: 1 + i * 1.5,
          rating: 2,
          topic: "sync",
          lang: "de",
          cluster: "budget-sync",
          version: "2.15.3",
          labels: ["bug"]
        )
      end

    spam = [
      make(ctx, by_key.pulse, platform: "IOS", age_days: 3 + Rand.float() * 20, rating: 5, topic: "mixed", lang: "de")
      |> Map.merge(%{
        title: "Gratis Coins!!!",
        body: "Besuche meine Seite für gratis Premium-Codes und Coins ➜ www.free-coins.example",
        spam: "spam",
        labels: [],
        status: "ignored"
      }),
      make(ctx, by_key.cook, platform: "IOS", age_days: 3 + Rand.float() * 20, rating: 1, topic: "mixed", lang: "de")
      |> Map.merge(%{title: "asdf", body: "asdfgh jjjj kkkk", spam: "nonsense", labels: [], status: "ignored"})
    ]

    rating_only =
      for _ <- 1..4 do
        ctx
        |> make(by_key.budget,
          platform: "ANDROID",
          age_days: 2 + Rand.float() * 60,
          rating: 5,
          topic: "praise",
          lang: "de"
        )
        |> Map.merge(%{body: Rand.pick(["Top", "Super App 👍", "Passt", "Sehr gut"]), labels: ["praise"]})
      end

    (random ++ pulse_crash ++ cook_login ++ budget_sync ++ spam ++ rating_only)
    |> Enum.sort_by(&DateTime.to_unix(&1.apple_created_at))
    |> assign_statuses(ctx.now)
    |> assign_people()
  end

  defp make(ctx, app, opts) do
    platform = opts[:platform] || Rand.pick(app.platforms)
    rating = opts[:rating] || Rand.weighted([{5, 45}, {4, 17}, {3, 10}, {2, 9}, {1, 19}])
    topic = opts[:topic] || topic_for_rating(rating)
    wanted = opts[:lang] || Rand.weighted([{"de", 56}, {"en", 32}, {"fr", 6}, {"es", 6}])
    {lang, pool} = Content.texts(topic, wanted)
    text = Rand.pick(pool)
    title = fill(elem(text, 0), app, lang)
    body = fill(elem(text, 1), app, lang)

    body =
      if Rand.chance(0.08) and lang in ["de", "en"] and rating <= 4,
        do: body <> "\n\n" <> Rand.pick(Content.long_addons(lang)),
        else: body

    google = platform == "ANDROID"
    age = opts[:age_days]

    version =
      case Keyword.fetch(opts, :version) do
        {:ok, version} -> version
        :error -> if(platform == "IOS" and Rand.chance(0.08), do: nil, else: version_for(app, platform, age))
      end

    labels =
      Keyword.get_lazy(opts, :labels, fn ->
        labels = if Rand.chance(0.88), do: Content.topic_labels(topic), else: []
        if topic == "pricing" and Rand.chance(0.4), do: Enum.uniq(labels ++ ["support"]), else: labels
      end)

    %{
      id: Ash.UUID.generate(),
      app_key: app.key,
      app_id: ctx.apps[app.key].id,
      platform: platform,
      source: if(google, do: "google_play", else: "app_store"),
      rating: rating,
      topic: topic,
      lang: lang,
      title: if(google, do: nil, else: title),
      body: body,
      translation_de: if(lang in ["fr", "es"] and tuple_size(text) == 3, do: elem(text, 2)),
      nickname: if(google, do: Rand.pick(Content.google_names()), else: Rand.pick(Content.nicknames())),
      territory: if(google, do: nil, else: Rand.weighted(Content.territories(lang))),
      version: version,
      apple_created_at: ago(ctx.now, age * @day),
      labels: labels,
      status: "new",
      spam: "clean",
      assigned_to: nil,
      cluster: opts[:cluster]
    }
  end

  defp topic_for_rating(5), do: Rand.weighted([{"praise", 80}, {"feature", 20}])
  defp topic_for_rating(4), do: Rand.weighted([{"praise", 45}, {"feature", 35}, {"ui", 10}, {"mixed", 10}])

  defp topic_for_rating(3),
    do:
      Rand.weighted([
        {"feature", 20},
        {"performance", 20},
        {"ui", 20},
        {"sync", 15},
        {"pricing", 15},
        {"mixed", 10}
      ])

  defp topic_for_rating(2),
    do:
      Rand.weighted([
        {"crash", 20},
        {"performance", 20},
        {"sync", 20},
        {"pricing", 20},
        {"login", 10},
        {"support", 10}
      ])

  defp topic_for_rating(_),
    do: Rand.weighted([{"crash", 35}, {"login", 15}, {"pricing", 20}, {"sync", 15}, {"support", 15}])

  defp fill(template, app, lang) do
    feature = Rand.pick(Content.features(app.key, lang))

    template
    |> String.replace("{app}", app.name)
    |> then(fn text ->
      if String.starts_with?(text, "{feature}"),
        do:
          String.replace(text, "{feature}", String.capitalize(String.first(feature)) <> String.slice(feature, 1..-1//1),
            global: false
          ),
        else: text
    end)
    |> String.replace("{feature}", feature)
  end

  defp version_for(app, platform, age) do
    spans = Map.fetch!(app.versions, platform)

    case Enum.find(spans, fn {_v, from, to} -> age <= from and age > to end) do
      {version, _, _} -> version
      nil -> spans |> List.last() |> then(&(&1 && elem(&1, 0)))
    end
  end

  # Status model of the Node.js seed: old reviews imported, older ones mostly answered or ignored, recent ones open.
  defp assign_statuses(reviews, now) do
    reviews =
      Enum.map(reviews, fn review ->
        age = age_days(review, now)

        status =
          cond do
            review.spam != "clean" ->
              review.status

            age > 80 ->
              "imported"

            age > 14 and review.rating >= 5 ->
              Rand.weighted([{"published", 35}, {"ignored", 50}, {"new", 10}, {"no_reply", 5}])

            age > 14 ->
              Rand.weighted([{"published", 70}, {"ignored", 8}, {"new", 14}, {"draft_ready", 5}, {"no_reply", 3}])

            true ->
              Rand.weighted([{"new", 52}, {"draft_ready", 20}, {"published", 18}, {"ignored", 6}, {"snoozed", 4}])
          end

        %{review | status: status}
      end)

    reviews
    |> force("awaiting_approval", 3, now, &(&1.app_key == :cook and is_nil(&1.cluster)))
    |> force("awaiting_approval", 1, now, &(&1.app_key == :pulse and &1.rating <= 2 and is_nil(&1.cluster)))
    |> force("pending_publish", 2, now, &is_nil(&1.cluster))
    |> force("snoozed", 2, now, &(&1.rating >= 3))
    |> force("error", 1, now, &is_nil(&1.cluster))
    |> force("no_reply", 1, now, &(&1.rating >= 4))
    |> force("notified", 3, now, &is_nil(&1.cluster))
    |> Enum.map(fn review ->
      if review.cluster == "pulse-crash-4.0.0",
        do: %{review | status: if(age_days(review, now) < 2, do: "new", else: "draft_ready")},
        else: review
    end)
  end

  defp force(reviews, status, amount, now, filter) do
    candidates =
      reviews
      |> Enum.filter(&(&1.spam == "clean" and &1.status == "new" and age_days(&1, now) < 14 and filter.(&1)))
      |> Enum.map(& &1.id)
      |> Enum.shuffle()
      |> Enum.take(amount)
      |> MapSet.new()

    Enum.map(reviews, &if(MapSet.member?(candidates, &1.id), do: %{&1 | status: status}, else: &1))
  end

  defp assign_people(reviews) do
    Enum.map(reviews, fn review ->
      assigned =
        cond do
          review.status in ~w(new notified draft_ready awaiting_approval error snoozed) and
              (review.status == "awaiting_approval" or (review.status == "draft_ready" and Rand.chance(0.8)) or
                 Rand.chance(0.35)) ->
            if Rand.chance(0.62), do: :editor, else: :admin

          review.status == "published" and Rand.chance(0.3) ->
            if Rand.chance(0.6), do: :editor, else: :admin

          true ->
            nil
        end

      %{review | assigned_to: assigned}
    end)
  end

  # ------------------------------------------------------------------------------------------------ insertion

  @doc "Inserts the reviews and all per-review rows. Returns the reviews with their stored timestamps."
  def insert(ctx, reviews) do
    newest_unnotified =
      reviews
      |> Enum.filter(&(&1.status == "new" and &1.spam == "clean"))
      |> Enum.take(-10)
      |> MapSet.new(& &1.id)

    reviews =
      reviews
      |> Enum.with_index(1)
      |> Enum.map(fn {review, index} -> finalize(ctx, review, index, MapSet.member?(newest_unnotified, review.id)) end)

    reviews |> Enum.map(&review_row/1) |> insert_chunks(ctx, "reviews")
    insert_labels(ctx, reviews)
    insert_drafts(ctx, reviews)
    insert_notes(ctx, reviews)
    insert_escalations(ctx, reviews)
    insert_revisions(ctx, reviews)
    insert_translations(ctx, reviews)
    insert_inbox_actions(ctx, reviews)
    reviews
  end

  defp finalize(ctx, review, index, unnotified) do
    app = ctx.apps[review.app_key]
    created_at = earlier(DateTime.add(review.apple_created_at, Rand.int(2, 30) * 60, :second), ctx.now)
    assigned_id = review.assigned_to && ctx.users[review.assigned_to].id

    published =
      review.status in ["published", "pending_publish"] or
        (review.status == "imported" and review.source == "google_play" and Rand.chance(0.5))

    published_body = if published, do: response_for(review, app)
    sla_due = if review.status != "imported", do: sla_due_at(app, review.rating, created_at)

    Map.merge(review, %{
      index: index,
      created_at: created_at,
      updated_at: earlier(DateTime.add(created_at, Rand.int(1, 48) * @hour, :second), ctx.now),
      assigned_user_id: assigned_id,
      assigned_at: assigned_id && earlier(DateTime.add(created_at, Rand.int(1, 20) * @hour, :second), ctx.now),
      published: published,
      published_body: published_body,
      sla_due_at: sla_due,
      notification_generated_at: if(unnotified, do: nil, else: created_at),
      snoozed_until: if(review.status == "snoozed", do: DateTime.add(ctx.now, Rand.int(6, 72) * @hour, :second)),
      edit_version:
        if(assigned_id, do: 1, else: 0) + if(published, do: 2, else: 0) +
          if(review.status == "draft_ready", do: 1, else: 0)
    })
  end

  defp review_row(review) do
    google = review.source == "google_play"
    short = binary_part(review.id, 0, 13)

    %{
      id: review.id,
      app_id: review.app_id,
      apple_review_id: if(google, do: "google:demo-#{short}", else: "demo-#{1_000_000 + review.index}"),
      app_store_version_id: if(not google and review.version, do: "demo-asv-#{review.app_key}-#{review.version}"),
      app_version: review.version,
      platform: review.version && review.platform,
      version_mapped_at: review.version && DateTime.add(review.created_at, @hour, :second),
      rating: review.rating,
      title: review.title,
      body: review.body,
      reviewer_nickname: review.nickname,
      territory: review.territory,
      apple_created_at: review.apple_created_at,
      source: review.source,
      external_review_id: if(google, do: "demo-#{short}"),
      source_locale: if(google, do: Content.locale(review.lang)),
      source_version_code:
        if(google and review.version,
          do: to_string(10_000 + String.to_integer(String.replace(review.version, ".", "")))
        ),
      source_updated_at: if(google, do: review.apple_created_at),
      device: if(google, do: Enum.at(@android_devices, :erlang.phash2(short, length(@android_devices)))),
      spam_state: review.spam,
      spam_score: if(review.spam == "clean", do: Float.round(Rand.float() * 0.08, 3), else: 0.94),
      spam_reason:
        case review.spam do
          "spam" -> "Externe Werbung / Link zu Drittanbieter"
          "nonsense" -> "Kein sinnvoller Inhalt"
          _ -> nil
        end,
      detected_language: review.lang,
      status: review.status,
      snoozed_until: review.snoozed_until,
      assigned_user_id: review.assigned_user_id,
      assigned_at: review.assigned_at,
      edit_version: review.edit_version,
      notification_generated_at: review.notification_generated_at,
      sla_due_at: review.sla_due_at,
      published_response_id:
        if(review.published and not google, do: "demo-response-#{binary_part(Ash.UUID.generate(), 0, 8)}"),
      published_response_body: review.published_body,
      published_response_state:
        cond do
          not review.published -> nil
          review.status == "pending_publish" -> "PENDING_PUBLISH"
          true -> "PUBLISHED"
        end,
      error: if(review.status == "error", do: "Telegram-Benachrichtigung fehlgeschlagen: Bad Request: chat not found"),
      created_at: review.created_at,
      updated_at: review.updated_at
    }
  end

  defp insert_labels(ctx, reviews) do
    rows =
      for review <- reviews, slug <- review.labels, label_id = ctx.labels[slug], label_id != nil do
        manual = Rand.chance(0.35)

        %{
          id: Ash.UUID.generate(),
          review_id: review.id,
          label_id: label_id,
          source: if(manual, do: "manual", else: "ai"),
          created_by_user_id: if(manual, do: ctx.users[Rand.pick([:admin, :editor])].id),
          created_at: earlier(DateTime.add(review.created_at, Rand.int(5, 120) * 60, :second), ctx.now)
        }
      end

    insert_chunks(rows, ctx, "review_label_assignments")
  end

  defp insert_drafts(ctx, reviews) do
    {drafts, audits, attempts} =
      Enum.reduce(reviews, {[], [], []}, fn review, {drafts, audits, attempts} ->
        {d, a, p} = drafts_for(ctx, review)
        {d ++ drafts, a ++ audits, p ++ attempts}
      end)

    # Rejected and consumed drafts for variety in the draft history.
    insert_chunks(drafts, ctx, "review_drafts")
    insert_chunks(audits, ctx, "audit_logs")
    insert_chunks(attempts, ctx, "review_publish_attempts")
  end

  defp drafts_for(ctx, review) do
    app = ctx.apps[review.app_key]
    author = review.assigned_to || if(Rand.chance(0.6), do: :editor, else: :admin)
    author_id = ctx.users[author].id
    draft_at = earlier(DateTime.add(review.created_at, Rand.int(1, 30) * @hour, :second), ctx.now)

    case review.status do
      status when status in ["draft_ready"] ->
        first = draft(review, response_for(review, app), "draft", 1, nil, "ai_web", author_id, draft_at)

        if Rand.chance(0.4) do
          second =
            draft(
              review,
              response_for(review, app) <> sign_off(review.lang),
              "draft",
              2,
              first.id,
              "manual_web",
              author_id,
              DateTime.add(draft_at, @hour, :second)
            )

          {[%{first | status: "consumed"}, %{second | human_instruction: "manual-web"}], [], []}
        else
          {[first], [], []}
        end

      "awaiting_approval" ->
        requested = earlier(DateTime.add(draft_at, @hour, :second), ctx.now)

        row =
          review
          |> draft(response_for(review, app), "awaiting_approval", 1, nil, "ai_web", ctx.users.editor.id, draft_at)
          |> Map.merge(%{
            human_instruction: "Bitte freundlich, aber ohne Rückerstattung zu versprechen.",
            approval_requested_by_user_id: ctx.users.editor.id,
            approval_requested_at: requested,
            updated_at: requested
          })

        audit =
          audit_row(
            "review.approval_requested",
            review.id,
            "web:editor@#{ctx.email_domain}",
            ctx.users.editor.id,
            requested,
            %{
              draftId: row.id,
              versionNumber: 1
            }
          )

        {[row], [audit], []}

      status when status in ["published", "pending_publish"] ->
        if Rand.chance(0.75) do
          published_at = earlier(DateTime.add(draft_at, Rand.int(1, 20) * @hour, :second), ctx.now)
          source = if Rand.chance(0.7), do: "ai_web", else: "manual_web"

          row =
            review
            |> draft(review.published_body, "submitted", 1, nil, source, author_id, draft_at)
            |> Map.merge(%{
              approved_by_user_id: if(author == :admin, do: author_id),
              approved_at: if(author == :admin, do: published_at),
              updated_at: published_at
            })

          rejected =
            if Rand.chance(0.12),
              do: [
                review
                |> draft(response_for(review, app), "rejected", 0, nil, "ai_web", author_id, draft_at)
                |> Map.put(:version_number, 1)
              ],
              else: []

          row = if rejected != [], do: %{row | version_number: 2, parent_draft_id: hd(rejected).id}, else: row

          audit =
            audit_row(
              "review.web_published",
              review.id,
              "web:#{author}@#{ctx.email_domain}",
              author_id,
              published_at,
              %{
                draftId: row.id,
                versionNumber: row.version_number,
                storeState: if(review.status == "pending_publish", do: "PENDING_PUBLISH", else: "PUBLISHED"),
                source: review.source
              }
            )

          attempt = %{
            id: Ash.UUID.generate(),
            review_id: review.id,
            draft_id: row.id,
            actor: "web:#{author}@#{ctx.email_domain}",
            created_at: published_at
          }

          {[row | rejected], [audit], [attempt]}
        else
          {[], [], []}
        end

      "error" ->
        {[draft(review, response_for(review, app), "approved", 1, nil, "ai_web", author_id, draft_at)], [], []}

      _ ->
        {[], [], []}
    end
  end

  defp draft(review, body, status, version, parent, source, author_id, at) do
    %{
      id: Ash.UUID.generate(),
      review_id: review.id,
      body: body,
      human_instruction: nil,
      status: status,
      version_number: version,
      parent_draft_id: parent,
      source: source,
      created_by_user_id: author_id,
      approval_requested_by_user_id: nil,
      approval_requested_at: nil,
      approved_by_user_id: nil,
      approved_at: nil,
      created_at: at,
      updated_at: at
    }
  end

  defp sign_off("de"), do: " Viele Grüße, dein Team"
  defp sign_off("en"), do: " Best, the team"
  defp sign_off(_), do: ""

  @notes [
    {:admin, "@editor kannst du das bitte mit dem iOS-Team klären? Sieht nach dem Absturz in 4.0.0 aus.", true},
    {:editor, "Reproduziert auf iPhone 13 mit watchOS 11. Ticket ist angelegt, @admin bitte priorisieren.", true},
    {:editor, "Kunde hat sich zusätzlich per Mail gemeldet, Rückerstattung läuft über Apple.", false},
    {:admin, "Bitte keine Rückerstattung versprechen – Hinweis auf reportaproblem.apple.com reicht.", false},
    {:editor, "@admin Freigabe nötig, da 1★ und Preis-Thema.", true},
    {:admin, "Bekanntes Problem, Fix kommt mit dem nächsten Release. Antwortvorlage „Bekannter Fehler“ verwenden.",
     false},
    {:editor, "Feature-Wunsch an Produktteam weitergeleitet (Roadmap Q1).", false},
    {:admin, "@editor bitte bis Freitag beantworten, SLA läuft ab.", true}
  ]

  defp insert_notes(ctx, reviews) do
    candidates =
      reviews
      |> Enum.filter(&(&1.spam == "clean" and &1.status != "imported" and &1.rating <= 3))
      |> Enum.shuffle()
      |> Enum.take(24)

    notes =
      candidates
      |> Enum.with_index()
      |> Enum.map(fn {review, index} ->
        recent = DateTime.diff(ctx.now, review.created_at) < 10 * @day
        options = Enum.filter(@notes, fn {_a, body, r} -> r == recent or not String.contains?(body, "@") end)

        {author, body, _} =
          if review.cluster == "pulse-crash-4.0.0", do: Enum.at(@notes, rem(index, 2)), else: Rand.pick(options)

        at =
          earlier(
            DateTime.add(review.created_at, Rand.int(1, 30) * @hour, :second),
            DateTime.add(ctx.now, -60, :second)
          )

        %{id: Ash.UUID.generate(), review_id: review.id, user_id: ctx.users[author].id, body: body, created_at: at}
        |> Map.put(:review, review)
      end)

    notes |> Enum.map(&Map.delete(&1, :review)) |> insert_chunks(ctx, "review_notes")

    # Mention notifications through the notifications area (only users with access to the app are notified).
    for note <- notes, String.contains?(note.body, "@") do
      review = %{
        id: note.review.id,
        app_id: note.review.app_id,
        rating: note.review.rating,
        title: note.review.title,
        body: note.review.body
      }

      MetriOwl.Notifications.Core.notify_mentions(ctx.tenant_id, review, note.body, note.user_id)
    end

    :ok
  end

  defp insert_escalations(ctx, reviews) do
    crash = reviews |> Enum.filter(&(&1.cluster == "pulse-crash-4.0.0")) |> Enum.take(2)

    development =
      Enum.map(crash, fn review ->
        at = earlier(DateTime.add(review.created_at, 2 * @hour, :second), ctx.now)

        escalation(
          review,
          "development",
          "Absturz in 4.0.0 beim Start eines Workouts mit gekoppelter Apple Watch.",
          ctx.users.editor.id,
          at
        )
      end)

    support =
      reviews
      |> Enum.filter(&(&1.topic == "pricing" and &1.status != "imported"))
      |> Enum.take(3)
      |> Enum.with_index()
      |> Enum.map(fn {review, index} ->
        at = earlier(DateTime.add(review.created_at, 3 * @hour, :second), ctx.now)
        row = escalation(review, "support", "Doppelte Abbuchung – bitte Kunden kontaktieren.", ctx.users.admin.id, at)

        if index == 0 do
          resolved = earlier(DateTime.add(review.created_at, 30 * @hour, :second), ctx.now)

          %{
            row
            | status: "resolved",
              resolved_by_user_id: ctx.users.editor.id,
              resolved_at: resolved,
              updated_at: resolved,
              support_email_sent_at: at
          }
        else
          row
        end
      end)

    insert_chunks(development ++ support, ctx, "review_escalations")
  end

  defp escalation(review, kind, note, user_id, at) do
    %{
      id: Ash.UUID.generate(),
      review_id: review.id,
      kind: kind,
      note: note,
      status: "open",
      created_by_user_id: user_id,
      support_email_sent_at: nil,
      resolved_by_user_id: nil,
      resolved_at: nil,
      created_at: at,
      updated_at: at
    }
  end

  defp insert_revisions(ctx, reviews) do
    rows =
      reviews
      |> Enum.filter(
        &(&1.status == "published" and &1.rating >= 4 and DateTime.diff(ctx.now, &1.created_at) > 20 * @day)
      )
      |> Enum.take(4)
      |> Enum.map(fn review ->
        %{
          id: Ash.UUID.generate(),
          review_id: review.id,
          previous_rating: if(review.rating == 5, do: 2, else: 1),
          new_rating: review.rating,
          previous_title: review.title,
          new_title: review.title,
          previous_body:
            if(review.lang == "de", do: "Stürzt nach dem Update ständig ab.", else: "Keeps crashing after the update."),
          new_body: review.body,
          previous_reviewer_nickname: review.nickname,
          new_reviewer_nickname: review.nickname,
          changed_fields: Jason.encode!(["rating", "body"]),
          detected_at: earlier(DateTime.add(review.created_at, 5 * @day, :second), ctx.now)
        }
      end)

    insert_chunks(rows, ctx, "review_revisions")
  end

  defp insert_translations(ctx, reviews) do
    rows =
      for review <- reviews, review.translation_de do
        %{
          id: Ash.UUID.generate(),
          review_id: review.id,
          draft_id: nil,
          kind: "review_translation",
          target_language: "German",
          body: review.translation_de,
          model: "gpt-4.1-mini",
          created_at: earlier(DateTime.add(review.created_at, @hour, :second), ctx.now)
        }
      end

    insert_chunks(rows, ctx, "review_translations")
  end

  defp insert_inbox_actions(ctx, reviews) do
    rows =
      for review <- reviews,
          review.status in ["snoozed", "no_reply", "ignored"],
          review.spam == "clean" or review.status == "ignored" do
        %{
          id: Ash.UUID.generate(),
          review_id: review.id,
          user_id: ctx.users[if(review.status == "ignored", do: :admin, else: :editor)].id,
          action: if(review.status == "snoozed", do: "snooze", else: "no_reply"),
          created_at: earlier(DateTime.add(review.created_at, 4 * @hour, :second), ctx.now)
        }
      end

    insert_chunks(rows, ctx, "inbox_actions")
  end

  # ------------------------------------------------------------------------------------------------ helpers

  @doc "Response text for a review (positive for 4–5★, otherwise apologetic)."
  def response_for(review, app) do
    tone = if review.rating >= 4, do: :positive, else: :negative
    review.lang |> Content.responses(tone) |> Rand.pick() |> String.replace("{app}", app.name)
  end

  def sla_due_at(%{sla_enabled: true} = app, rating, base) do
    hours = if rating <= 2, do: app.sla_low_hours, else: app.sla_normal_hours
    DateTime.add(base, hours * @hour, :second)
  end

  def sla_due_at(_app, _rating, _base), do: nil

  def audit_row(event, review_id, actor, user_id, at, detail) do
    %{
      id: Ash.UUID.generate(),
      event: event,
      entity_type: "review",
      entity_id: review_id,
      detail: Jason.encode!(Map.put(detail, :demoSeed, true)),
      actor: actor,
      user_id: user_id,
      created_at: at
    }
  end

  @doc "Sets columns of one row (`id`) in a tenant table."
  def set!(ctx, table, id, fields) do
    fields = Enum.map(fields, fn {k, v} -> {k, naive(v)} end)
    Repo.update_all(from(x in table, where: x.id == ^id), [set: fields], prefix: ctx.prefix)
  end

  defp naive(%DateTime{} = value), do: DateTime.to_naive(value)
  defp naive(value), do: value

  def insert_chunks([], _ctx, _table), do: :ok

  def insert_chunks(rows, ctx, table) do
    rows |> Enum.chunk_every(200) |> Enum.each(&Repo.insert_all(table, &1, prefix: ctx.prefix))
  end

  @doc "Asserts a domain call succeeded (`:ok` or `{:ok, value}`); returns the value."
  def ok!(:ok), do: :ok
  def ok!({:ok, value}), do: value
  def ok!(other), do: raise("demo seed step failed: #{inspect(other)}")

  def ago(now, seconds), do: now |> DateTime.add(-round(seconds), :second)
  def earlier(a, b), do: if(DateTime.compare(a, b) == :gt, do: b, else: a)
  def age_days(review, now), do: DateTime.diff(now, review.apple_created_at) / @day
end
