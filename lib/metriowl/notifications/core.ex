defmodule MetriOwl.Notifications.Core do
  @moduledoc """
  Creating notifications (owner: Notifications, port of `notifyUser` and the `notify*` helpers of
  src/lib/notifications.ts).

  A notification row is only written when the user is enabled, the event is enabled and at least one channel
  wants it: web (master + matrix), email (address + master + matrix; `digest_pending` when the daily digest is
  on), push (≥ 1 browser subscription + master + matrix), Telegram (linked Telegram id + master + matrix).
  The web channel is not a column: inbox and badge filter by the web matrix on read.

  Noise guards (docs/NOTIFICATIONS_CONCEPT.md): hints and reports of a muted app are not created
  (`Preferences.app_muted?/3`), reports honour the user's report toggles (`:report_kind`), a `:group_key` exists at
  most once per user, and with `dedupe: true` (producers without their own dedupe state) a notification without
  review whose type, app, title and body equal one of the last 24 hours is not created again.
  """

  require Ash.Query
  alias MetriOwl.Notifications.{Data, LocalTime, Notification, Preferences, PushSubscription}

  @doc """
  The calendar day of a user, in the time zone of their notification settings (default Europe/Vienna), for texts
  such as "yesterday".
  """
  @spec local_today(String.t(), String.t(), DateTime.t()) :: Date.t()
  def local_today(tenant_id, user_id, now \\ DateTime.utc_now()) do
    Date.from_iso8601!(LocalTime.parts(Preferences.for_user(tenant_id, user_id).timezone, now).date_key)
  end

  @doc """
  The end of the user's current day (the next local midnight, as a UTC `DateTime`), in the time zone of their
  notification settings (default Europe/Vienna); for "due today".
  """
  @spec local_day_end(String.t(), String.t(), DateTime.t()) :: DateTime.t()
  def local_day_end(tenant_id, user_id, now \\ DateTime.utc_now()) do
    LocalTime.day_end(Preferences.for_user(tenant_id, user_id).timezone, now)
  end

  @doc """
  Notify one user (`type` e.g. \"assigned\", \"mention\", \"approval_required\", \"escalation\"; \"assignment\" is
  accepted as an alias of \"assigned\"). Options: `:review_id`, `:app_id`, `:title`, `:body`, `:rating`,
  `:group_key` (at most once per user), `:report_kind` (`weekly`, `brief`, `sales`; report toggles), `:dedupe`
  (skip an identical notification of the last 24 hours).
  Returns `:ok` (also when nothing was created).
  """
  def notify_user(tenant_id, user_id, type, opts \\ []) do
    _ = create(tenant_id, user_id, type, opts)
    :ok
  end

  @doc "Like `notify_user/4` but returns `{:ok, notification_id}` or `:skipped`."
  def create(tenant_id, user_id, type, opts \\ []) do
    type = normalize_type(type)

    with %{enabled: true} = user <- Data.user(tenant_id, user_id),
         ctx = Preferences.load(tenant_id, user.id),
         true <- Preferences.event_enabled?(ctx.prefs, type, opts[:rating]),
         true <- Preferences.report_enabled?(ctx.prefs, opts[:report_kind]),
         false <- Preferences.app_muted?(ctx.prefs, type, opts[:app_id]),
         false <- duplicate?(tenant_id, user.id, type, opts) do
      rating = opts[:rating]
      web = Preferences.channel_enabled?(ctx, type, "web", rating)
      email = present?(user.email) and Preferences.channel_enabled?(ctx, type, "email", rating)
      push = has_push_subscription?(tenant_id, user.id) and Preferences.channel_enabled?(ctx, type, "push", rating)
      telegram = present?(user.telegram_user_id) and Preferences.channel_enabled?(ctx, type, "telegram", rating)

      if web or email or push or telegram do
        notification =
          Data.create!(tenant_id, Notification, %{
            user_id: user.id,
            type: type,
            title: to_string(opts[:title] || ""),
            body: to_string(opts[:body] || ""),
            review_id: opts[:review_id],
            app_id: opts[:app_id],
            group_key: opts[:group_key],
            email_status: email_status(email, ctx.prefs),
            push_status: if(push, do: "pending", else: "skipped"),
            telegram_status: if(telegram, do: "pending", else: "skipped")
          })

        MetriOwl.Notifications.Inbox.broadcast_changed(tenant_id, user.id)
        {:ok, notification.id}
      else
        :skipped
      end
    else
      _ -> :skipped
    end
  end

  @duplicate_window_hours 24

  # A group key exists once per user; other notifications without review are not repeated within 24 hours.
  defp duplicate?(tenant_id, user_id, type, opts) do
    case opts[:group_key] do
      key when is_binary(key) and key != "" ->
        Notification
        |> Ash.Query.filter(user_id == ^user_id and group_key == ^key)
        |> exists?(tenant_id)

      _ ->
        recent_duplicate?(tenant_id, user_id, type, opts)
    end
  end

  defp recent_duplicate?(tenant_id, user_id, type, opts) do
    if opts[:dedupe] == true and is_nil(opts[:review_id]) do
      since = DateTime.add(DateTime.utc_now(), -@duplicate_window_hours, :hour)
      title = to_string(opts[:title] || "")
      body = to_string(opts[:body] || "")
      app_id = opts[:app_id]

      Notification
      |> Ash.Query.filter(
        user_id == ^user_id and type == ^type and title == ^title and body == ^body and created_at >= ^since and
          is_nil(review_id)
      )
      |> then(fn query ->
        if is_nil(app_id),
          do: Ash.Query.filter(query, is_nil(app_id)),
          else: Ash.Query.filter(query, app_id == ^app_id)
      end)
      |> exists?(tenant_id)
    else
      false
    end
  end

  defp exists?(query, tenant_id), do: query |> Ash.Query.limit(1) |> Ash.read!(Data.opts(tenant_id)) |> Kernel.!=([])

  defp email_status(false, _prefs), do: "skipped"
  defp email_status(true, %{email_digest_enabled: true}), do: "digest_pending"
  defp email_status(true, _prefs), do: "pending"

  defp normalize_type(type) when is_atom(type), do: type |> Atom.to_string() |> normalize_type()
  defp normalize_type("assignment"), do: "assigned"
  defp normalize_type(type), do: type

  defp present?(value), do: is_binary(value) and value != ""

  @doc "True when the user has at least one browser push subscription."
  def has_push_subscription?(tenant_id, user_id) do
    PushSubscription
    |> Ash.Query.filter(user_id == ^user_id)
    |> Ash.Query.limit(1)
    |> Ash.read!(Data.opts(tenant_id))
    |> Kernel.!=([])
  end

  # ------------------------------------------------------------------------------------------- notify helpers

  @doc "New-review notification for every user who can access the app."
  def notify_new_review(tenant_id, review, app) do
    version = if present?(review.app_version), do: " · Version #{review.app_version}", else: ""
    title = "#{review.rating}★ Review für #{app.name}#{version}"

    body =
      case [review.title, review.body] |> Enum.filter(&present?/1) |> Enum.join(" — ") do
        "" -> "Neue App-Store-Bewertung ohne Text."
        text -> text
      end

    for user <- Data.users_for_app(tenant_id, app.id) do
      create(tenant_id, user.id, "new_review",
        title: title,
        body: body,
        review_id: review.id,
        app_id: app.id,
        rating: review.rating
      )
    end
  end

  @doc """
  Support notification (interface for the support area): a new conversation or a new message of an app user, for every
  enabled user who can access the app, with the type `support_message` (personal settings: event, matrix, muted apps).
  Users without access to the app get nothing. Content of blocked (hidden) installations must not be passed in; the
  caller decides that.

  Options: `:title`, `:body` (the quoted text of the user), `:group_key` (at most once per user, e.g.
  `"support:message:<id>"`). Returns the created notification ids (users whose settings switch the type off are
  skipped).
  """
  def notify_support_message(tenant_id, app_id, opts \\ []) do
    case Data.app(tenant_id, app_id) do
      %{} = app ->
        for user <- Data.users_for_app(tenant_id, app.id),
            {:ok, id} <-
              [
                create(tenant_id, user.id, "support_message",
                  title: opts[:title] || "Neue Support-Nachricht: #{app.name}",
                  body: opts[:body],
                  app_id: app.id,
                  group_key: opts[:group_key]
                )
              ],
            do: id

      _ ->
        []
    end
  end

  @doc "Notify the assignee of a review."
  def notify_assignment(tenant_id, review, assignee_id, _actor \\ nil) do
    with review when not is_nil(review) <- review_struct(tenant_id, review),
         %{} = app <- Data.app(tenant_id, review.app_id) do
      notify_user(tenant_id, assignee_id, "assigned",
        title: "Review zugewiesen: #{app.name}",
        body: "#{review.rating}★ · #{first_present([review.title, review.body]) || "Bewertung ohne Text"}",
        review_id: review.id,
        app_id: app.id,
        rating: review.rating
      )
    end

    :ok
  end

  @doc "Notify the author of an AI draft that it is ready (`draft.created_by_user_id`)."
  def notify_draft_ready(tenant_id, review, draft) do
    with review when not is_nil(review) <- review_struct(tenant_id, review),
         %{} = app <- Data.app(tenant_id, review.app_id),
         user_id when is_binary(user_id) <- Map.get(draft, :created_by_user_id) do
      version = Map.get(draft, :version_number)
      version_text = if is_integer(version) and version > 0, do: " · Entwurf Version #{version}", else: ""

      notify_user(tenant_id, user_id, "draft_ready",
        title: "KI-Entwurf fertig: #{app.name}",
        body: "#{review.rating}★ Review#{version_text} ist bereit zur Prüfung.",
        review_id: review.id,
        app_id: app.id,
        rating: review.rating
      )
    end

    :ok
  end

  @doc "Notify users mentioned with @username in a note (not the author; only users with access to the app)."
  def notify_mentions(tenant_id, review, note, author) do
    _ = mention_ids(tenant_id, review, note, author)
    :ok
  end

  @doc "Like `notify_mentions/4` but returns the created notification ids."
  def mention_ids(tenant_id, review, note, author) do
    body = note_body(note)
    author_id = user_id_of(author)

    usernames =
      ~r/(^|\s)@([a-z0-9._-]{2,64})\b/i
      |> Regex.scan(body)
      |> MapSet.new(fn [_, _, name] -> String.downcase(name) end)

    with false <- MapSet.size(usernames) == 0,
         review when not is_nil(review) <- review_struct(tenant_id, review),
         %{} = app <- Data.app(tenant_id, review.app_id) do
      allowed = tenant_id |> Data.users_for_app(app.id) |> MapSet.new(& &1.id)

      for user <- Data.users(tenant_id),
          user.enabled,
          user.id != author_id,
          MapSet.member?(usernames, String.downcase(user.username)),
          MapSet.member?(allowed, user.id),
          {:ok, id} <-
            [
              create(tenant_id, user.id, "mention",
                title: "Du wurdest erwähnt: #{app.name}",
                body: body,
                review_id: review.id,
                app_id: app.id,
                rating: review.rating
              )
            ],
          do: id
    else
      _ -> []
    end
  end

  @doc "Notify assignee and app admins that publishing failed."
  def notify_publish_error(tenant_id, review, message) do
    with review when not is_nil(review) <- review_struct(tenant_id, review),
         %{} = app <- Data.app(tenant_id, review.app_id) do
      assignee =
        case Data.user(tenant_id, review.assigned_user_id) do
          %{enabled: true} = user -> [user]
          _ -> []
        end

      recipients = Enum.uniq_by(assignee ++ Data.admins_for_app(tenant_id, app.id), & &1.id)

      for user <- recipients do
        create(tenant_id, user.id, "publish_error",
          title: "Veröffentlichung fehlgeschlagen: #{app.name}",
          body: to_string(message),
          review_id: review.id,
          app_id: app.id,
          rating: review.rating
        )
      end
    end

    :ok
  end

  @doc "Notify admins (with access to the app) that a draft awaits approval."
  def notify_approval_required(tenant_id, review, _draft, requested_by) do
    with review when not is_nil(review) <- review_struct(tenant_id, review),
         %{} = app <- Data.app(tenant_id, review.app_id) do
      name = display_name(tenant_id, requested_by)

      for admin <- Data.admins_for_app(tenant_id, app.id) do
        create(tenant_id, admin.id, "approval_required",
          title: "Freigabe erforderlich: #{app.name}",
          body: "#{name} hat einen Antwortentwurf für einen #{review.rating}★ Review zur Freigabe eingereicht.",
          review_id: review.id,
          app_id: app.id,
          rating: review.rating
        )
      end
    end

    :ok
  end

  # ------------------------------------------------------------------------------------------- helpers

  defp review_struct(tenant_id, review_id) when is_binary(review_id), do: Data.review(tenant_id, review_id)
  defp review_struct(_tenant_id, %{id: _, app_id: _, rating: _} = review), do: review
  defp review_struct(_tenant_id, _), do: nil

  defp note_body(note) when is_binary(note), do: note
  defp note_body(%{body: body}) when is_binary(body), do: body
  defp note_body(_), do: ""

  defp user_id_of(%MetriOwl.Actor{user_id: id}), do: id
  defp user_id_of(%{id: id}), do: id
  defp user_id_of(id) when is_binary(id), do: id
  defp user_id_of(_), do: nil

  defp display_name(_tenant_id, %MetriOwl.Actor{user: %{display_name: name}}), do: name
  defp display_name(_tenant_id, %{display_name: name}) when is_binary(name), do: name

  defp display_name(tenant_id, id) when is_binary(id) do
    case Data.user(tenant_id, id) do
      %{display_name: name} -> name
      _ -> "Ein Benutzer"
    end
  end

  defp display_name(_tenant_id, _), do: "Ein Benutzer"

  defp first_present(values), do: Enum.find(values, &present?/1)
end
