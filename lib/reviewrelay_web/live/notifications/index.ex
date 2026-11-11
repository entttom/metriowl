defmodule ReviewRelayWeb.NotificationsLive.Index do
  @moduledoc """
  Personal notification inbox (port of src/app/notifications/page.tsx and the read/retry routes). Shows the newest
  250 notifications of the signed-in user whose web channel is enabled, `?filter=unread` for unread ones, the
  delivery state per channel and retry buttons for failed email/push/Telegram deliveries.
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.NotificationsComponents
  alias ReviewRelay.Notifications.{Inbox, SalesLink}
  alias ReviewRelayWeb.{Format, I18n}

  @impl true
  def mount(_params, _session, socket) do
    # `ReviewRelayWeb.LiveHooks` subscribes to the notification topic and updates the nav badge; the inbox also reloads.
    {:ok,
     socket
     |> ReviewRelayWeb.LiveHooks.forward_notifications_changed()
     |> assign(page_title: dgettext("notifications", "Notifications"))}
  end

  @impl true
  def handle_info(:notifications_changed, socket), do: {:noreply, load(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def handle_params(params, _url, socket) do
    {:noreply, socket |> assign(:only_unread, params["filter"] == "unread") |> load()}
  end

  defp load(socket) do
    page = Inbox.page(socket.assigns.current_actor, socket.assigns.only_unread)
    assign(socket, page: page, now: DateTime.utc_now())
  end

  @impl true
  def handle_event("mark_read", %{"id" => id}, socket) when is_binary(id) and id != "" do
    socket.assigns.current_actor |> Inbox.mark_read(id) |> feedback(socket)
  end

  def handle_event("mark_read", _params, socket) do
    socket.assigns.current_actor |> Inbox.mark_read(nil) |> feedback(socket)
  end

  def handle_event("retry", %{"id" => id, "channel" => channel}, socket) do
    socket.assigns.current_actor |> Inbox.retry(id, channel) |> feedback(socket)
  end

  defp feedback({:ok, message}, socket),
    do: {:noreply, socket |> put_flash(:info, I18n.error_message(message, socket.assigns.locale)) |> load()}

  defp feedback({:error, message}, socket),
    do: {:noreply, socket |> put_flash(:error, I18n.error_message(message, socket.assigns.locale)) |> load()}

  defp t(assigns, de, en), do: I18n.tr(assigns.locale, de, en)

  @labels %{
    "new_review" => {"Neues Review", "New review"},
    "assigned" => {"Zuweisung", "Assignment"},
    "mention" => {"Erwähnung", "Mention"},
    "draft_ready" => {"KI-Entwurf fertig", "AI draft ready"},
    "publish_error" => {"Veröffentlichungsfehler", "Publishing error"},
    "approval_required" => {"Freigabe erforderlich", "Approval required"},
    "sla_warning" => {"SLA-Warnung", "SLA warning"},
    "sla_breach" => {"SLA überschritten", "SLA breached"},
    "trend_alert" => {"Trendwarnung", "Trend alert"},
    "escalation" => {"Eskalation", "Escalation"},
    "sales_alert" => {"Umsatz-Hinweis", "Sales alert"}
  }

  # Bodies of these types quote customers or teammates; only system-written text is localised.
  @quoted_body_types ~w(new_review assigned mention publish_error)

  defp body_text("new_review", "Neue App-Store-Bewertung ohne Text.", locale),
    do: I18n.tr(locale, "Neue App-Store-Bewertung ohne Text.", "New App Store rating without text.")

  defp body_text(type, body, _locale) when type in @quoted_body_types, do: body
  defp body_text(_type, body, locale), do: ReviewRelayWeb.IntelI18n.text(body, locale)

  defp type_label(type, locale) do
    case @labels[type] do
      {de, en} -> I18n.tr(locale, de, en)
      nil -> String.replace(type, "_", " ")
    end
  end

  defp type_tone(type) when type in ["publish_error", "sla_breach"], do: "bad"

  defp type_tone(type) when type in ["sla_warning", "approval_required", "trend_alert", "escalation", "sales_alert"],
    do: "warn"

  defp type_tone(_), do: "neutral"

  defp status_label(status, locale) do
    case status do
      "pending" -> I18n.tr(locale, "wartet", "pending")
      "digest_pending" -> I18n.tr(locale, "im Tages-Digest", "in daily digest")
      "sent" -> I18n.tr(locale, "gesendet", "sent")
      "skipped" -> I18n.tr(locale, "nicht aktiviert", "not enabled")
      "error" -> I18n.tr(locale, "fehlgeschlagen", "failed")
      other -> other
    end
  end

  defp status_tone("sent"), do: "good"
  defp status_tone("error"), do: "bad"
  defp status_tone(status) when status in ["pending", "digest_pending"], do: "warn"
  defp status_tone(_), do: "neutral"

  defp channels(row, locale) do
    [
      {"email", I18n.tr(locale, "E-Mail", "Email"), row.email_status, row.email_error},
      {"push", "Push", row.push_status, row.push_error},
      {"telegram", "Telegram", row.telegram_status, row.telegram_error}
    ]
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
    >
      <div class="ixPage">
        <.page_header
          title={t(assigns, "Benachrichtigungen", "Notifications")}
          description={
            t(
              assigns,
              "Deine persönlichen Hinweise zu Reviews, Freigaben, Erwähnungen und Eskalationen.",
              "Your personal updates about reviews, approvals, mentions and escalations."
            )
          }
        >
          <:actions>
            <.link class="button ghost" navigate="/notification-settings">{t(assigns, "Einstellungen", "Settings")}</.link>
            <button :if={@page.unread > 0} type="button" class="button secondary" phx-click="mark_read">
              {t(assigns, "Alle als gelesen markieren", "Mark all as read")}
            </button>
          </:actions>
        </.page_header>

        <div :if={!@page.web_enabled} class="ixCallout" role="status">
          <.pill tone="warn">{t(assigns, "Deaktiviert", "Disabled")}</.pill>
          <div>
            <strong>{t(assigns, "Web-Benachrichtigungen sind deaktiviert.", "Web notifications are disabled.")}</strong>
            <p>
              {t(
                assigns,
                "Aktiviere sie in den Einstellungen, damit neue Ereignisse wieder hier erscheinen.",
                "Enable them in settings so new events appear here again."
              )}
              <.link navigate="/notification-settings" style="color: var(--accent); font-weight: 700">
                {t(assigns, "Einstellungen öffnen", "Open settings")}
              </.link>
            </p>
          </div>
        </div>

        <.tabs
          :if={@page.visible_count > 0}
          label={t(assigns, "Filter", "Filter")}
          current={if @only_unread, do: "unread", else: "all"}
          items={[
            %{key: "all", href: "/notifications", label: t(assigns, "Alle", "All"), count: @page.visible_count},
            %{
              key: "unread",
              href: "/notifications?filter=unread",
              label: t(assigns, "Ungelesen", "Unread"),
              count: @page.unread,
              count_label: t(assigns, "#{@page.unread} ungelesen", "#{@page.unread} unread")
            }
          ]}
        />

        <section class="ixCard flush" aria-label={t(assigns, "Benachrichtigungen", "Notifications")}>
          <ul :if={@page.rows != []} class="ixRows">
            <li :for={row <- @page.rows} class={["ixRow", is_nil(row.read_at) && "ixUnread"]} id={"notification-#{row.id}"}>
              <% channels = channels(row, @locale) %>
              <% failed = Enum.filter(channels, fn {_, _, status, _} -> status == "error" end) %>
              <% {text, sales_path} = SalesLink.split(row.type, row.body) %>
              <div class="ixRowMain">
                <div class="ixRowTitle">
                  <span :if={is_nil(row.read_at)} class="ixDot" role="img" aria-label={t(assigns, "Ungelesen", "Unread")}></span>
                  <.pill tone={type_tone(row.type)}>{type_label(row.type, @locale)}</.pill>
                  <.link :if={row.review_id} navigate={"/reviews/#{row.review_id}"}>
                    {ReviewRelayWeb.IntelI18n.text(row.title, @locale)}
                  </.link>
                  <.link :if={!row.review_id && sales_path} navigate={sales_path}>
                    {ReviewRelayWeb.IntelI18n.text(row.title, @locale)}
                  </.link>
                  <span :if={!row.review_id && !sales_path}>{ReviewRelayWeb.IntelI18n.text(row.title, @locale)}</span>
                </div>
                <p :if={text != ""} class="ixRowText ixClamp3 ixPreLine">{body_text(row.type, text, @locale)}</p>
                <div class="ixRowMeta">
                  <time datetime={DateTime.to_iso8601(row.created_at)} title={Format.date_time(row.created_at, @locale)}>
                    {Format.relative(row.created_at, @locale, @now)}
                  </time>
                  <span :if={failed != []} class="ixDeltaBad">
                    {t(assigns, "Zustellproblem", "Delivery issue")}: {Enum.map_join(failed, ", ", &elem(&1, 1))}
                  </span>
                </div>
              </div>
              <div class="ixRowSide">
                <.link :if={row.review_id} class="button secondary sm" navigate={"/reviews/#{row.review_id}"}>
                  {t(assigns, "Review öffnen", "Open review")}
                </.link>
                <.link :if={!row.review_id && sales_path} class="button secondary sm" navigate={sales_path}>
                  {t(assigns, "Verkäufe öffnen", "Open sales")}
                </.link>
                <button
                  :if={is_nil(row.read_at)}
                  type="button"
                  class="button ghost sm"
                  phx-click="mark_read"
                  phx-value-id={row.id}
                >
                  {t(assigns, "Als gelesen markieren", "Mark read")}
                </button>
              </div>
              <.disclosure class="plain" summary={t(assigns, "Zustellung", "Delivery")}>
                <:meta :if={failed != []}>
                  <.pill tone="bad">{t(assigns, "#{length(failed)} fehlgeschlagen", "#{length(failed)} failed")}</.pill>
                </:meta>
                <div class="ixChips">
                  <.pill :for={{_key, label, status, _} <- channels} tone={status_tone(status)}>
                    {label} · {status_label(status, @locale)}
                  </.pill>
                </div>
                <div :if={failed != []} class="ixActions">
                  <button
                    :if={row.email_status == "error"}
                    type="button"
                    class="button secondary sm"
                    phx-click="retry"
                    phx-value-id={row.id}
                    phx-value-channel="email"
                  >
                    {t(assigns, "E-Mail erneut senden", "Retry email")}
                  </button>
                  <button
                    :if={row.push_status == "error"}
                    type="button"
                    class="button secondary sm"
                    phx-click="retry"
                    phx-value-id={row.id}
                    phx-value-channel="push"
                  >
                    {t(assigns, "Push erneut senden", "Retry push")}
                  </button>
                  <button
                    :if={row.telegram_status == "error"}
                    type="button"
                    class="button secondary sm"
                    phx-click="retry"
                    phx-value-id={row.id}
                    phx-value-channel="telegram"
                  >
                    {t(assigns, "Telegram erneut senden", "Retry Telegram")}
                  </button>
                </div>
                <div :if={Enum.any?(channels, &elem(&1, 3))} class="ixDisclosureStack">
                  <small :for={{_key, label, _status, error} <- channels} :if={error}>
                    <strong>{label}:</strong> {error}
                  </small>
                </div>
              </.disclosure>
            </li>
          </ul>
          <.empty_state
            :if={@page.rows == []}
            icon={if @only_unread, do: "check", else: "notifications"}
            title={
              if @only_unread,
                do: t(assigns, "Alles gelesen", "All caught up"),
                else: t(assigns, "Noch keine Benachrichtigungen", "No notifications yet")
            }
            text={
              if @only_unread,
                do: t(assigns, "Du hast alle Benachrichtigungen gelesen.", "You have read all notifications."),
                else:
                  t(
                    assigns,
                    "Hier erscheinen z. B. Zuweisungen, @Erwähnungen, Freigabeanfragen und SLA-Warnungen. Welche Ereignisse du bekommst, legst du in den Einstellungen fest.",
                    "Assignments, @mentions, approval requests and SLA warnings appear here, for example. Choose which events you get in the settings."
                  )
            }
          >
            <:action>
              <.link :if={@only_unread} class="button secondary sm" patch="/notifications">
                {t(assigns, "Alle anzeigen", "Show all")}
              </.link>
              <.link :if={!@only_unread} class="button secondary sm" navigate="/notification-settings">
                {t(assigns, "Benachrichtigungen einstellen", "Set up notifications")}
              </.link>
            </:action>
          </.empty_state>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
