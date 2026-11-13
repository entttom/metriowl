defmodule ReviewRelay.Notifications.EmailDelivery do
  @moduledoc """
  Email delivery steps of the delivery pass (`processPendingEmails` and `processDailyDigests` of
  src/lib/notifications.ts).

  * Pending emails: newest `limit * 10` pending rows are scanned (oldest first), at most `limit` sends/failures per
    pass, so one user's quiet hours cannot starve everyone else. Preferences are re-checked on delivery.
  * Digests: per user with email + digest, once per local day after `digest_hour`; at most 100 items are listed
    plus a hint for the rest; rows → sent and `last_digest_at` in one transaction.
  """

  require Ash.Query

  alias ReviewRelay.Notifications.{
    Data,
    LocalTime,
    Mailer,
    Notification,
    NotificationPreference,
    Preferences,
    SalesLink
  }

  @doc "Sends pending notification emails. Returns `%{sent, failed, skipped, deferred}`."
  def process_pending(tenant_id, limit \\ 20) do
    if Mailer.enabled?(tenant_id) do
      Notification
      |> Ash.Query.filter(email_status == "pending")
      |> Ash.Query.sort(created_at: :desc)
      |> Ash.Query.limit(limit * 10)
      |> Ash.read!(Data.opts(tenant_id))
      |> Enum.reverse()
      |> Enum.reduce_while({%{sent: 0, failed: 0, skipped: 0, deferred: 0}, %{}}, fn row, {acc, cache} ->
        if acc.sent + acc.failed >= limit do
          {:halt, {acc, cache}}
        else
          {ctx, cache} = context(tenant_id, row.user_id, cache)
          {:cont, {deliver_one(tenant_id, row, ctx, acc), cache}}
        end
      end)
      |> elem(0)
    else
      %{sent: 0, failed: 0, skipped: 0, deferred: 0}
    end
  end

  defp context(tenant_id, user_id, cache) do
    case Map.fetch(cache, user_id) do
      {:ok, ctx} ->
        {ctx, cache}

      :error ->
        ctx = %{user: Data.user(tenant_id, user_id), settings: Preferences.load(tenant_id, user_id)}
        {ctx, Map.put(cache, user_id, ctx)}
    end
  end

  defp deliver_one(tenant_id, row, %{user: user, settings: settings}, acc) do
    prefs = settings.prefs
    email_allowed = Preferences.channel_enabled?(settings, row.type, "email")
    has_email = user != nil and is_binary(user.email) and user.email != ""

    cond do
      user == nil or not user.enabled or not has_email or prefs.email_digest_enabled or not email_allowed ->
        status = if prefs.email_digest_enabled and has_email and email_allowed, do: "digest_pending", else: "skipped"
        Data.update!(tenant_id, row, %{email_status: status, email_error: nil})
        %{acc | skipped: acc.skipped + 1}

      Preferences.quiet_hours_block?(prefs, row.type) ->
        %{acc | deferred: acc.deferred + 1}

      true ->
        send_one(tenant_id, row, user, acc)
    end
  end

  defp send_one(tenant_id, row, user, acc) do
    {body, url} = content(tenant_id, row)
    link = if url, do: "\n\nIn ReviewRelay öffnen: #{url}", else: ""

    html =
      "<h2>#{escape(row.title)}</h2><p>#{escape(body) |> String.replace("\n", "<br>")}</p>" <>
        if(url, do: ~s(<p><a href="#{escape(url)}">In ReviewRelay öffnen</a></p>), else: "") <>
        ~s(<p style="color:#666;font-size:12px">Diese Nachricht wurde von ReviewRelay erzeugt.</p>)

    case Mailer.deliver(tenant_id, %{
           to: user.email,
           subject: "[ReviewRelay] #{row.title}",
           text: "#{row.title}\n\n#{body}#{link}",
           html: html
         }) do
      :ok ->
        Data.update!(tenant_id, row, %{email_status: "sent", email_error: nil, email_sent_at: Data.now()})
        %{acc | sent: acc.sent + 1}

      {:error, error} ->
        Data.update!(tenant_id, row, %{email_status: "error", email_error: Mailer.error_text(error)})
        %{acc | failed: acc.failed + 1}
    end
  end

  # Body and absolute link of a row. Sales alerts carry their in-app path as last body line (`SalesLink`).
  defp content(tenant_id, row) do
    case SalesLink.split(row.type, row.body) do
      {text, path} when is_binary(path) -> {text, Mailer.app_url(tenant_id, path)}
      _ -> {row.body, row.review_id && Mailer.review_url(tenant_id, row.review_id)}
    end
  end

  @doc "Sends due daily digests. Returns `%{sent, failed}`."
  def process_digests(tenant_id, now \\ DateTime.utc_now()) do
    if Mailer.enabled?(tenant_id) do
      tenant_id
      |> Data.users()
      |> Enum.filter(&(&1.enabled and is_binary(&1.email) and &1.email != ""))
      |> Enum.reduce(%{sent: 0, failed: 0}, fn user, acc -> digest_for(tenant_id, user, now, acc) end)
    else
      %{sent: 0, failed: 0}
    end
  end

  defp digest_for(tenant_id, user, now, acc) do
    ctx = Preferences.load(tenant_id, user.id)
    prefs = ctx.prefs
    local = LocalTime.parts(prefs.timezone, now)

    cond do
      not prefs.email_enabled or not prefs.email_digest_enabled -> acc
      local.hour < prefs.digest_hour -> acc
      prefs.last_digest_at && LocalTime.parts(prefs.timezone, prefs.last_digest_at).date_key == local.date_key -> acc
      true -> send_digest(tenant_id, user, ctx, acc)
    end
  end

  defp send_digest(tenant_id, user, ctx, acc) do
    all_rows =
      Notification
      |> Ash.Query.filter(user_id == ^user.id and email_status == "digest_pending")
      |> Ash.Query.sort(created_at: :asc)
      |> Ash.read!(Data.opts(tenant_id))

    {rows, disabled} = Enum.split_with(all_rows, &Preferences.channel_enabled?(ctx, &1.type, "email"))
    Enum.each(disabled, &Data.update!(tenant_id, &1, %{email_status: "skipped"}))

    if rows == [] do
      touch_last_digest(tenant_id, user.id)
      acc
    else
      count = length(rows)
      shown = Enum.take(rows, -100)
      more = count - length(shown)
      plural = if count == 1, do: "", else: "en"
      more_text = "Weitere #{more} Einträge findest du im Web-Posteingang."

      text_lines =
        Enum.map(shown, fn row ->
          {body, url} = content(tenant_id, row)
          "• #{row.title}\n  #{body}" <> if(url, do: "\n  #{url}", else: "")
        end)

      html_items =
        Enum.map_join(shown, "", fn row ->
          {body, url} = content(tenant_id, row)
          label = if row.type in SalesLink.types(), do: "In ReviewRelay öffnen", else: "Review öffnen"

          ~s(<li style="margin-bottom:14px"><strong>#{escape(row.title)}</strong><br>) <>
            String.replace(escape(body), "\n", "<br>") <>
            if(url, do: ~s(<br><a href="#{escape(url)}">#{label}</a>), else: "") <> "</li>"
        end)

      message = %{
        to: user.email,
        subject: "[ReviewRelay] Tagesübersicht – #{count} Benachrichtigung#{plural}",
        text:
          "ReviewRelay Tagesübersicht\n\n#{Enum.join(text_lines, "\n\n")}" <>
            if(more > 0, do: "\n\n" <> more_text, else: ""),
        html:
          "<h2>ReviewRelay Tagesübersicht</h2><p>#{count} Benachrichtigung#{plural} seit der letzten Übersicht.</p><ul>#{html_items}</ul>" <>
            if(more > 0, do: "<p>#{more_text}</p>", else: "")
      }

      case Mailer.deliver(tenant_id, message) do
        :ok ->
          mark_digest_sent(tenant_id, user.id, rows)

          ReviewRelay.Audit.log(tenant_id, "notifications.digest_sent",
            entity_type: "user",
            entity_id: user.id,
            user_id: user.id,
            actor: "worker",
            detail: %{count: count, timezone: ctx.prefs.timezone, digestHour: ctx.prefs.digest_hour}
          )

          %{acc | sent: acc.sent + 1}

        {:error, error} ->
          text = Mailer.error_text(error)
          Enum.each(rows, &Data.update!(tenant_id, &1, %{email_error: text}))
          %{acc | failed: acc.failed + 1}
      end
    end
  end

  defp mark_digest_sent(tenant_id, user_id, rows) do
    now = Data.now()

    ReviewRelay.Repo.transaction(fn ->
      Enum.each(rows, &Data.update!(tenant_id, &1, %{email_status: "sent", email_error: nil, email_sent_at: now}))
      touch_last_digest(tenant_id, user_id, now)
    end)
  end

  defp touch_last_digest(tenant_id, user_id, now \\ Data.now()) do
    case NotificationPreference |> Ash.Query.filter(user_id == ^user_id) |> Ash.read_one!(Data.opts(tenant_id)) do
      nil -> :ok
      row -> Data.update!(tenant_id, row, %{last_digest_at: now})
    end
  end

  @doc "HTML escaping of `& < > \" '`."
  def escape(nil), do: ""

  def escape(value) do
    value
    |> to_string()
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&#39;")
  end
end
