defmodule ReviewRelayWeb.NotificationsLive.Settings do
  @moduledoc """
  Personal notification settings for every role (port of src/app/notification-settings/page.tsx with
  AccountEmailField, NotificationMatrix and PushControls). Saving runs `ReviewRelay.Notifications.PersonalSettings.save/3`
  (validation, step-up for a changed sign-in email, matrix, re-statusing of pending deliveries).
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.NotificationsComponents
  alias ReviewRelay.Notifications.{Data, Mailer, PersonalSettings, Preferences}
  alias ReviewRelayWeb.I18n

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: dgettext("notifications", "My notifications"), client_ip: client_ip(socket))
     |> load()}
  end

  defp client_ip(socket) do
    if connected?(socket) do
      peer =
        case get_connect_info(socket, :peer_data) do
          %{address: address} -> address |> :inet.ntoa() |> to_string()
          _ -> nil
        end

      ReviewRelay.Auth.ClientIP.from_headers(get_connect_info(socket, :x_headers) || [], peer)
    end
  end

  defp load(socket) do
    %{tenant_id: tenant_id, user_id: user_id} = socket.assigns.current_actor
    user = Data.user(tenant_id, user_id)
    email = (user && user.email) || ""

    assign(socket,
      user: user,
      prefs: Preferences.for_user(tenant_id, user_id),
      matrix: Preferences.matrix(tenant_id, user_id),
      smtp_enabled: Mailer.enabled?(tenant_id),
      initial_email: email,
      email: email
    )
  end

  @impl true
  def handle_event("change", params, socket) do
    {:noreply, assign(socket, :email, to_string(params["email"] || socket.assigns.email))}
  end

  def handle_event("save", params, socket) do
    case PersonalSettings.save(socket.assigns.current_actor, params, socket.assigns.client_ip) do
      {:ok, message, detail} ->
        {:noreply,
         socket
         |> put_flash(:info, flash(message, detail, socket.assigns.locale))
         |> push_navigate(to: "/notification-settings")}

      {:error, message, detail} ->
        {:noreply, put_flash(socket, :error, flash(message, detail, socket.assigns.locale))}
    end
  end

  def handle_event("test_push", _params, socket) do
    case PersonalSettings.test_push(socket.assigns.current_actor) do
      {:ok, message, detail} -> {:noreply, put_flash(socket, :info, flash(message, detail, socket.assigns.locale))}
      {:error, message, detail} -> {:noreply, put_flash(socket, :error, flash(message, detail, socket.assigns.locale))}
    end
  end

  @doc false
  def flash(message, nil, locale), do: I18n.error_message(message, locale)

  def flash(message, detail, locale),
    do: %{message: I18n.error_message(message, locale), detail: I18n.error_message(detail, locale)}

  defp t(assigns, de, en), do: I18n.tr(assigns.locale, de, en)

  @types [
    {"new_review", "Neues Review", "New review"},
    {"assigned", "Zuweisung", "Assignment"},
    {"mention", "@Erwähnung", "@mention"},
    {"draft_ready", "KI-Entwurf fertig", "AI draft ready"},
    {"publish_error", "Veröffentlichungsfehler", "Publishing error"},
    {"approval_required", "Freigabe erforderlich", "Approval required"},
    {"sla_warning", "SLA-Warnung", "SLA warning"},
    {"sla_breach", "SLA überschritten", "SLA breached"},
    {"trend_alert", "Trendwarnung", "Trend alert"},
    {"escalation", "Eskalation", "Escalation"},
    {"sales_alert", "Umsatz-Hinweis", "Sales alert"}
  ]

  defp events(locale), do: Enum.map(@types, fn {value, de, en} -> {value, I18n.tr(locale, de, en)} end)

  defp channels(locale),
    do: [{"web", "Web"}, {"email", I18n.tr(locale, "E-Mail", "Email")}, {"push", "Push"}, {"telegram", "Telegram"}]

  defp email_changed?(assigns),
    do: String.downcase(String.trim(assigns.email)) != String.downcase(String.trim(assigns.initial_email))

  defp pad(n), do: n |> Integer.to_string() |> String.pad_leading(2, "0")

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        channel_count:
          Enum.count(
            [
              assigns.prefs.web_enabled,
              assigns.prefs.email_enabled,
              assigns.prefs.push_enabled,
              assigns.prefs.telegram_enabled
            ],
            & &1
          ),
        is_admin: ReviewRelay.Actor.admin?(assigns.current_actor)
      )

    ~H"""
    <Layouts.app
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      main_class="admMain"
    >
      <div class="admContent admSingle">
        <ReviewRelayWeb.SettingsComponents.setup_return_bar summary={@nav_counts && @nav_counts.setup} />
        <.page_header
          class="admPageHeader"
          title={t(assigns, "Meine Benachrichtigungen", "My notifications")}
          description={
            t(
              assigns,
              "Lege fest, welche Ereignisse dich über Web, E-Mail, Push oder Telegram erreichen. Gilt nur für dein Konto.",
              "Choose which events reach you through web, email, push or Telegram. Applies to your account only."
            )
          }
        >
          <:actions>
            <.link class="button secondary" navigate="/notifications">{t(assigns, "Zum Posteingang", "Open inbox")}</.link>
          </:actions>
        </.page_header>

        <form
          id="notification-settings-form"
          class="admForm"
          phx-change="change"
          phx-submit="save"
          style="gap: var(--space-5)"
        >
          <.adm_section
            id="account-email"
            title={t(assigns, "Konto-E-Mail", "Account email")}
            description={
              t(
                assigns,
                "An diese Adresse gehen E-Mail-Benachrichtigungen.",
                "Email notifications are sent to this address."
              )
            }
          >
            <label class="admField">
              <span class="admLabel">{t(assigns, "E-Mail-Adresse", "Email address")}</span>
              <input
                type="email"
                name="email"
                value={@email}
                required
                maxlength="254"
                autocomplete="email"
                autocapitalize="none"
                spellcheck="false"
                inputmode="email"
                placeholder="name@example.com"
                aria-controls="current-password-field"
              />
              <small class="fieldHint admHint">
                {t(
                  assigns,
                  "Das ist auch deine Anmelde-Adresse. Eine Änderung gilt sofort für die Anmeldung.",
                  "This is also your sign-in address. A change applies to sign-in immediately."
                )}
              </small>
              <small class="fieldError admError">
                {t(assigns, "Bitte eine gültige E-Mail-Adresse eingeben.", "Please enter a valid email address.")}
              </small>
            </label>
            <div id="current-password-field" aria-live="polite">
              <label :if={email_changed?(assigns)} class="admField">
                <span class="admLabel">{t(assigns, "Aktuelles Passwort", "Current password")}</span>
                <input type="password" name="currentPassword" autocomplete="current-password" maxlength="1024" required />
                <small class="fieldHint admHint">
                  {t(
                    assigns,
                    "Zur Bestätigung erforderlich, weil sich deine Anmelde-Adresse ändert.",
                    "Required to confirm, because your sign-in address changes."
                  )}
                </small>
                <small class="fieldError admError">
                  {t(assigns, "Bitte dein aktuelles Passwort eingeben.", "Please enter your current password.")}
                </small>
              </label>
            </div>
          </.adm_section>

          <.adm_section
            id="channels"
            title={t(assigns, "Kanäle", "Channels")}
            description={
              t(
                assigns,
                "Grundsätzlich erlaubte Zustellwege. Pro Ereignis kannst du sie unten feiner einstellen.",
                "Delivery channels you allow in general. Fine-tune them per event below."
              )
            }
          >
            <:status>
              <.status_pill tone={if @channel_count > 0, do: "good", else: "warn"}>
                {t(assigns, "#{@channel_count} von 4 aktiv", "#{@channel_count} of 4 on")}
              </.status_pill>
            </:status>
            <div class="admCheckGroup">
              <.check_field
                name="webEnabled"
                label={t(assigns, "Web-Benachrichtigungen", "Web notifications")}
                description={t(assigns, "Im Posteingang von ReviewRelay.", "In the ReviewRelay inbox.")}
                checked={@prefs.web_enabled}
              />
              <.check_field
                name="emailEnabled"
                label={t(assigns, "E-Mail", "Email")}
                description={
                  if !@smtp_enabled,
                    do:
                      t(
                        assigns,
                        "Hinweis: Der E-Mail-Versand (SMTP) ist für diesen Arbeitsbereich noch nicht aktiv.",
                        "Note: email delivery (SMTP) is not active for this workspace yet."
                      )
                }
                checked={@prefs.email_enabled}
              />
              <input type="hidden" name="pushEnabledPresent" value="1" />
              <.check_field
                name="pushEnabled"
                label={t(assigns, "Browser-Push", "Browser push")}
                description={
                  t(
                    assigns,
                    "Auf Geräten, auf denen du Push unten aktiviert hast.",
                    "On devices where you enabled push below."
                  )
                }
                checked={@prefs.push_enabled}
              />
              <.check_field
                name="telegramEnabled"
                label={t(assigns, "Telegram-Direktnachrichten", "Telegram direct messages")}
                description={
                  if @user && @user.telegram_user_id not in [nil, ""],
                    do: t(assigns, "Telegram ist mit deinem Konto verknüpft.", "Telegram is linked to your account."),
                    else:
                      t(
                        assigns,
                        "Noch nicht verknüpft – ein Admin kann deine Telegram-ID unter Benutzer & Zugriffe hinterlegen.",
                        "Not linked yet – an admin can add your Telegram ID under Users & access."
                      )
                }
                checked={@prefs.telegram_enabled}
              />
            </div>
          </.adm_section>

          <.adm_section
            id="events"
            title={t(assigns, "Ereignisse & Kanäle", "Events & channels")}
            description={
              t(assigns, "Über welche Kanäle du einzelne Ereignisse erhältst.", "Which channels deliver each event.")
            }
          >
            <.notification_matrix
              events={events(@locale)}
              channels={channels(@locale)}
              values={@matrix}
              event_column_label={t(assigns, "Ereignis", "Event")}
              disable_all_label={t(assigns, "Alle deaktivieren", "Disable all")}
            />
            <.field
              label={t(assigns, "„Neues Review“ nur bis", "“New review” only up to")}
              hint={
                t(
                  assigns,
                  "Benachrichtigt nur bei Reviews mit höchstens dieser Sternezahl.",
                  "Only notifies for reviews with at most this many stars."
                )
              }
            >
              <select name="newReviewMaxRating">
                <option :for={rating <- 1..5} value={rating} selected={rating == @prefs.new_review_max_rating}>
                  {rating} ★
                </option>
              </select>
            </.field>
          </.adm_section>

          <.adm_section
            id="digest"
            title={t(assigns, "E-Mail-Zusammenfassung", "Email digest")}
            description={
              t(assigns, "Bündelt E-Mails zu einer Nachricht pro Tag.", "Bundles emails into one message per day.")
            }
          >
            <:status>
              <.status_pill :if={@prefs.email_digest_enabled} tone="good">{pad(@prefs.digest_hour)}:00</.status_pill>
              <.status_pill :if={!@prefs.email_digest_enabled}>{t(assigns, "Aus", "Off")}</.status_pill>
            </:status>
            <.check_field
              name="emailDigestEnabled"
              label={
                t(assigns, "Tägliche Zusammenfassung statt einzelner E-Mails", "Daily digest instead of individual emails")
              }
              checked={@prefs.email_digest_enabled}
            />
            <div class="admGrid2">
              <.field label={t(assigns, "Uhrzeit", "Time")}>
                <select name="digestHour">
                  <option :for={hour <- 0..23} value={hour} selected={hour == @prefs.digest_hour}>{pad(hour)}:00</option>
                </select>
              </.field>
              <.field
                label={t(assigns, "Zeitzone", "Time zone")}
                hint={t(assigns, "IANA-Name, z. B. Europe/Vienna.", "IANA name, e.g. Europe/Vienna.")}
              >
                <input
                  name="timezone"
                  value={@prefs.timezone}
                  placeholder="Europe/Vienna"
                  autocomplete="off"
                  spellcheck="false"
                />
              </.field>
            </div>
          </.adm_section>

          <.adm_section
            id="quiet-hours"
            title={t(assigns, "Ruhezeiten", "Quiet hours")}
            description={
              t(
                assigns,
                "In diesem Zeitraum werden Benachrichtigungen gesammelt statt sofort zugestellt.",
                "During this period notifications are held back instead of delivered immediately."
              )
            }
          >
            <:status>
              <.status_pill :if={@prefs.quiet_hours_enabled} tone="good">
                {@prefs.quiet_start}–{@prefs.quiet_end}
              </.status_pill>
              <.status_pill :if={!@prefs.quiet_hours_enabled}>{t(assigns, "Aus", "Off")}</.status_pill>
            </:status>
            <.check_field
              name="quietHoursEnabled"
              label={t(assigns, "Ruhezeiten aktivieren", "Enable quiet hours")}
              checked={@prefs.quiet_hours_enabled}
            />
            <div class="admGrid2">
              <.field label={t(assigns, "Von", "From")}>
                <input type="time" name="quietStart" value={@prefs.quiet_start} />
              </.field>
              <.field label={t(assigns, "Bis", "Until")}>
                <input type="time" name="quietEnd" value={@prefs.quiet_end} />
              </.field>
            </div>
            <.check_field
              name="criticalBypassQuietHours"
              label={
                t(
                  assigns,
                  "Kritische Meldungen trotzdem sofort zustellen",
                  "Still deliver critical notifications immediately"
                )
              }
              description={
                t(
                  assigns,
                  "Kritisch: Veröffentlichungsfehler, SLA-Überschreitungen und Eskalationen.",
                  "Critical: publishing errors, SLA breaches and escalations."
                )
              }
              checked={@prefs.critical_bypass_quiet_hours}
            />
          </.adm_section>

          <div class="admSaveBar">
            <span class="admFootNote">{t(
              assigns,
              "Speichert alle persönlichen Einstellungen oben.",
              "Saves all personal settings above."
            )}</span>
            <button class="button" type="submit">{t(assigns, "Einstellungen speichern", "Save settings")}</button>
          </div>
        </form>

        <.adm_section
          id="push-device"
          title={t(assigns, "Push auf diesem Gerät", "Push on this device")}
          description={
            t(
              assigns,
              "Browser-Benachrichtigungen werden pro Gerät und Browser aktiviert.",
              "Browser notifications are enabled per device and browser."
            )
          }
        >
          <.push_controls locale={@locale} />
        </.adm_section>

        <div :if={@is_admin} class="notice info admNoticeRow">
          <p>
            {t(
              assigns,
              "E-Mail-Versand (SMTP) und Browser-Push für den ganzen Arbeitsbereich richtest du unter Einstellungen ein.",
              "Set up email delivery (SMTP) and browser push for the whole workspace in Settings."
            )}
          </p>
          <.link class="button secondary sm" navigate="/settings/delivery">{t(
            assigns,
            "E-Mail & Push einrichten",
            "Set up email & push"
          )}</.link>
        </div>
        <div :if={!@is_admin} class="notice info">
          <p>
            {t(
              assigns,
              "E-Mail-Versand (SMTP) und Browser-Push für den Arbeitsbereich werden von einem Admin verwaltet.",
              "Email delivery (SMTP) and workspace browser push are managed by an admin."
            )}
          </p>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
