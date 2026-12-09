defmodule MetriOwlWeb.NotificationsLive.Index do
  @moduledoc """
  Personal notification inbox (port of src/app/notifications/page.tsx and the read/retry routes). Shows the newest
  250 notifications of the signed-in user whose web channel is enabled, `?filter=unread` for unread ones,
  `?class=action|info|report` for one urgency class (`Notifications.Preferences.class/1`), the delivery state per
  channel and retry buttons for failed email/push/Telegram deliveries.
  """
  use MetriOwlWeb, :live_view

  import MetriOwlWeb.NotificationsComponents
  alias MetriOwl.Notifications.{Inbox, Preferences, SalesLink}
  alias MetriOwlWeb.{Format, I18n}

  @impl true
  def mount(_params, _session, socket) do
    # `MetriOwlWeb.LiveHooks` subscribes to the notification topic and updates the nav badge; the inbox also reloads.
    {:ok,
     socket
     |> MetriOwlWeb.LiveHooks.forward_notifications_changed()
     |> assign(page_title: dgettext("notifications", "Notifications"))}
  end

  @impl true
  def handle_info(:notifications_changed, socket), do: {:noreply, load(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def handle_params(params, _url, socket) do
    {:noreply,
     socket
     |> assign(only_unread: params["filter"] == "unread", class: class_param(params["class"]))
     |> load()}
  end

  defp class_param("action"), do: :action
  defp class_param("info"), do: :info
  defp class_param("report"), do: :report
  defp class_param(_), do: nil

  defp load(socket) do
    page = Inbox.page(socket.assigns.current_actor, socket.assigns.only_unread, socket.assigns.class)
    assign(socket, page: page, now: DateTime.utc_now())
  end

  # Inbox URL keeping the other filter.
  defp inbox_path(only_unread, class) do
    query =
      [only_unread && {"filter", "unread"}, class && {"class", Atom.to_string(class)}]
      |> Enum.filter(& &1)

    if query == [], do: "/notifications", else: "/notifications?" <> URI.encode_query(query)
  end

  defp class_items(assigns) do
    unread = assigns.page.class_unread

    [{nil, t(assigns, "Alle Arten", "All kinds"), nil}] ++
      for class <- [:action, :info, :report] do
        {class, class_label(class, assigns.locale), Map.get(unread, class, 0)}
      end
  end

  defp unread_in_view(page, nil), do: page.unread
  defp unread_in_view(page, class), do: Map.get(page.class_unread, class, 0)

  defp class_label(:action, locale), do: I18n.tr(locale, "Handeln", "Action needed")
  defp class_label(:info, locale), do: I18n.tr(locale, "Hinweise", "Updates")
  defp class_label(:report, locale), do: I18n.tr(locale, "Berichte", "Reports")

  @impl true
  def handle_event("mark_read", %{"id" => id}, socket) when is_binary(id) and id != "" do
    socket.assigns.current_actor |> Inbox.mark_read(id) |> feedback(socket)
  end

  def handle_event("mark_read", _params, %{assigns: %{class: nil}} = socket) do
    socket.assigns.current_actor |> Inbox.mark_read(nil) |> feedback(socket)
  end

  def handle_event("mark_read", _params, socket) do
    socket.assigns.current_actor |> Inbox.mark_class_read(socket.assigns.class) |> feedback(socket)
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
    "sales_alert" => {"Umsatz-Hinweis", "Sales alert"},
    "source_error" => {"Datenabruf gestört", "Data import failing"},
    "support_message" => {"Support-Nachricht", "Support message"},
    "report" => {"Bericht", "Report"}
  }

  # Bodies of these types quote customers or teammates; only system-written text is localised.
  @quoted_body_types ~w(new_review assigned mention publish_error support_message)

  defp body_text("new_review", "Neue App-Store-Bewertung ohne Text.", locale),
    do: I18n.tr(locale, "Neue App-Store-Bewertung ohne Text.", "New App Store rating without text.")

  defp body_text(type, body, _locale) when type in @quoted_body_types, do: body
  defp body_text(_type, body, locale), do: MetriOwlWeb.IntelI18n.text(body, locale)

  defp type_label(type, locale) do
    case @labels[type] do
      {de, en} -> I18n.tr(locale, de, en)
      nil -> String.replace(type, "_", " ")
    end
  end

  # Tone from the urgency class: failures red, other action items amber, updates and reports neutral.
  defp type_tone(type) when type in ["publish_error", "sla_breach", "source_error"], do: "bad"

  defp type_tone(type) do
    if Preferences.class(type) == :action, do: "warn", else: "neutral"
  end

  defp link_label("/sales" <> _, locale), do: I18n.tr(locale, "Verkäufe öffnen", "Open sales")
  defp link_label("/analytics" <> _, locale), do: I18n.tr(locale, "Bericht öffnen", "Open report")
  defp link_label("/support" <> _, locale), do: I18n.tr(locale, "Konversation öffnen", "Open conversation")
  defp link_label(_path, locale), do: I18n.tr(locale, "Store-Konten öffnen", "Open store accounts")

  # A skip with a note was not caused by the settings (hourly limit, no or expired push subscription, new VAPID keys):
  # "not enabled" would be wrong there, the note in the delivery details says why.
  defp status_label("skipped", error, locale) when is_binary(error) and error != "",
    do: I18n.tr(locale, "nicht gesendet", "not sent")

  defp status_label(status, _error, locale) do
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
            <button
              :if={if @class, do: Map.get(@page.class_unread, @class, 0) > 0, else: @page.unread > 0}
              type="button"
              class="button secondary"
              phx-click="mark_read"
            >
              {if @class,
                do: t(assigns, "Diese als gelesen markieren", "Mark these as read"),
                else: t(assigns, "Alle als gelesen markieren", "Mark all as read")}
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

        <nav class="segmented" aria-label={t(assigns, "Art", "Kind")}>
          <.link
            :for={{class, label, count} <- class_items(assigns)}
            patch={inbox_path(@only_unread, class)}
            aria-current={if @class == class, do: "page"}
          >
            {label}
            <span :if={count && count > 0} class="badge ixPill">{count}</span>
          </.link>
        </nav>

        <.tabs
          :if={@page.visible_count > 0}
          label={t(assigns, "Filter", "Filter")}
          current={if @only_unread, do: "unread", else: "all"}
          items={[
            %{
              key: "all",
              href: inbox_path(false, @class),
              label: t(assigns, "Alle", "All"),
              count: @page.visible_count
            },
            %{
              key: "unread",
              href: inbox_path(true, @class),
              label: t(assigns, "Ungelesen", "Unread"),
              count: unread_in_view(@page, @class),
              count_label:
                t(
                  assigns,
                  "#{unread_in_view(@page, @class)} ungelesen",
                  "#{unread_in_view(@page, @class)} unread"
                )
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
                    {MetriOwlWeb.IntelI18n.text(row.title, @locale)}
                  </.link>
                  <.link :if={!row.review_id && sales_path} navigate={sales_path}>
                    {MetriOwlWeb.IntelI18n.text(row.title, @locale)}
                  </.link>
                  <span :if={!row.review_id && !sales_path}>{MetriOwlWeb.IntelI18n.text(row.title, @locale)}</span>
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
                  {link_label(sales_path, @locale)}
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
                  <.pill :for={{_key, label, status, error} <- channels} tone={status_tone(status)}>
                    {label} · {status_label(status, error, @locale)}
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
