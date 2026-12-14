defmodule MetriOwlWeb.NotificationsLive.Settings do
  @moduledoc """
  Personal notification settings for every role (port of src/app/notification-settings/page.tsx with
  AccountEmailField, NotificationMatrix and PushControls). Saving runs `MetriOwl.Notifications.PersonalSettings.save/3`
  (validation, step-up for a changed sign-in email, matrix, re-statusing of pending deliveries).
  """
  use MetriOwlWeb, :live_view

  import MetriOwlWeb.NotificationsComponents
  alias MetriOwl.Notifications.{Data, Mailer, PersonalSettings, Preferences}
  alias MetriOwlWeb.I18n

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: dgettext("notifications", "My notifications"),
       client_ip: MetriOwlWeb.AuthLive.Helpers.client_ip(socket)
     )
     |> load()}
  end

  defp load(socket) do
    %{tenant_id: tenant_id, user_id: user_id} = socket.assigns.current_actor
    user = Data.user(tenant_id, user_id)
    email = (user && user.email) || ""

    prefs = Preferences.for_user(tenant_id, user_id)
    matrix = Preferences.matrix(tenant_id, user_id)

    assign(socket,
      user: user,
      prefs: prefs,
      matrix: matrix,
      preset: Preferences.matching_preset(matrix),
      apps: Data.apps_for(socket.assigns.current_actor),
      muted: MapSet.new(Preferences.muted_app_ids(prefs)),
      smtp_enabled: Mailer.enabled?(tenant_id),
      initial_email: email,
      email: email,
      push_devices: push_devices(socket.assigns.current_actor)
    )
  end

  # Devices of the MetriOwl apps with a push target, by the names the user knows from Security.
  defp push_devices(actor) do
    names = Map.new(MetriOwl.Auth.OAuth.Devices.list(actor), &{&1.id, &1.name})

    actor.tenant_id
    |> MetriOwl.Notifications.DevicePush.targets_of(actor.user_id)
    |> Enum.filter(&Map.has_key?(names, &1.device_id))
    |> Enum.map(&%{id: &1.device_id, name: names[&1.device_id], platform: &1.platform})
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

  def handle_event("preset", %{"preset" => preset}, socket) do
    case PersonalSettings.apply_preset(socket.assigns.current_actor, preset) do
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
    {"mention", "Erwähnung", "Mention"},
    {"draft_ready", "KI-Entwurf fertig", "AI draft ready"},
    {"publish_error", "Veröffentlichungsfehler", "Publishing error"},
    {"approval_required", "Freigabe erforderlich", "Approval required"},
    {"sla_warning", "SLA-Warnung", "SLA warning"},
    {"sla_breach", "SLA überschritten", "SLA breached"},
    {"trend_alert", "Trendwarnung", "Trend alert"},
    {"escalation", "Eskalation", "Escalation"},
    {"sales_alert", "Umsatz-Hinweis", "Sales alert"},
    {"source_error", "Datenabruf gestört", "Data import failing"},
    {"support_message", "Support-Nachricht", "Support message"},
    {"report", "Bericht", "Report"}
  ]

  @classes %{
    action:
      {"Handeln", "Jemand muss etwas tun. Standard: alle Kanäle.", "Action needed",
       "Someone has to act. Default: every channel."},
    info:
      {"Hinweise", "Gut zu wissen. Standard: Posteingang und E-Mail, Push nur für schlechte Reviews.", "Updates",
       "Good to know. Default: inbox and email, push only for poor reviews."},
    report:
      {"Berichte", "Geplante Zusammenfassungen. Standard: Posteingang und E-Mail, kein Push.", "Reports",
       "Scheduled summaries. Default: inbox and email, no push."}
  }

  defp events(locale), do: Enum.map(@types, fn {value, de, en} -> {value, I18n.tr(locale, de, en)} end)

  defp event_groups(locale) do
    labels = Map.new(events(locale))

    for {class, types} <- Preferences.types_by_class() do
      {title_de, text_de, title_en, text_en} = @classes[class]
      {I18n.tr(locale, title_de, title_en), I18n.tr(locale, text_de, text_en), Enum.map(types, &{&1, labels[&1]})}
    end
  end

  @presets [
    {"essential", "Nur Wichtiges", "Essentials only",
     "Nur was Handeln erfordert, kommt über deine aktiven Kanäle. Alles andere nur im Posteingang.",
     "Only what needs action reaches your active channels. Everything else stays in the inbox."},
    {"balanced", "Ausgewogen", "Balanced",
     "Empfohlen: Handeln überall, Hinweise und Berichte im Posteingang und per E-Mail, Push nur für schlechte Reviews.",
     "Recommended: action everywhere, updates and reports in the inbox and by email, push only for poor reviews."},
    {"all", "Alles", "Everything", "Jedes Ereignis über jeden aktiven Kanal.",
     "Every event through every active channel."}
  ]

  defp presets(locale) do
    Enum.map(@presets, fn {key, de, en, text_de, text_en} ->
      {key, I18n.tr(locale, de, en), I18n.tr(locale, text_de, text_en)}
    end)
  end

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
        is_admin: MetriOwl.Actor.admin?(assigns.current_actor)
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
        <MetriOwlWeb.SettingsComponents.setup_return_bar summary={@nav_counts && @nav_counts.setup} />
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
            id="preset"
            title={t(assigns, "Voreinstellung", "Preset")}
            description={
              t(
                assigns,
                "Wie viel dich erreichen soll. Die Auswahl wird sofort gespeichert und ersetzt die Tabelle „Ereignisse & Kanäle“; nicht gespeicherte Änderungen weiter unten gehen dabei verloren.",
                "How much should reach you. The choice is saved right away and replaces the “Events & channels” table; unsaved changes further down are lost."
              )
            }
          >
            <:status>
              <.status_pill :if={is_nil(@preset)}>{t(assigns, "Eigene Auswahl", "Custom")}</.status_pill>
            </:status>
            <div class="segmented" role="group" aria-label={t(assigns, "Voreinstellung", "Preset")}>
              <button
                :for={{key, label, _text} <- presets(@locale)}
                type="button"
                phx-click="preset"
                phx-value-preset={key}
                aria-pressed={to_string(@preset == key)}
              >
                {label}
              </button>
            </div>
            <ul class="nfPresetHints">
              <li :for={{_key, label, text} <- presets(@locale)}><strong>{label}:</strong> {text}</li>
            </ul>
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
                description={t(assigns, "Im Posteingang von MetriOwl.", "In the MetriOwl inbox.")}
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
                label={t(assigns, "Push (Browser und App)", "Push (browser and app)")}
                description={
                  t(
                    assigns,
                    "In Browsern, in denen du Push unten aktiviert hast, und auf Geräten mit der MetriOwl-App.",
                    "In browsers where you enabled push below and on devices with the MetriOwl app."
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
              groups={event_groups(@locale)}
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
            <.field
              label={t(assigns, "Push für „Neues Review“ nur bis", "Push for “New review” only up to")}
              hint={
                t(
                  assigns,
                  "Push nur für Reviews mit höchstens dieser Sternezahl; bessere Reviews landen nur im Posteingang.",
                  "Push only for reviews with at most this many stars; better reviews only go to the inbox."
                )
              }
            >
              <select name="newReviewPushMaxRating">
                <option :for={rating <- 1..5} value={rating} selected={rating == @prefs.new_review_push_max_rating}>
                  {rating} ★
                </option>
              </select>
            </.field>
            <p class="fieldHint admHint">
              {t(
                assigns,
                "Push und Telegram sind auf höchstens 6 Hinweise und Berichte pro Stunde begrenzt. Was darüber hinausgeht, steht im Posteingang; du bekommst dann eine Sammelmeldung. Meldungen, bei denen du handeln musst, kommen immer.",
                "Push and Telegram are limited to 6 updates and reports per hour. Anything beyond that stays in the inbox and you get one summary instead. Notifications that need your action always come through."
              )}
            </p>
          </.adm_section>

          <.adm_section
            id="reports"
            title={t(assigns, "Berichte", "Reports")}
            description={
              t(
                assigns,
                "Welche geplanten Berichte dich benachrichtigen. Apps ohne Aktivität werden weggelassen; der Wochenbericht kommt ab der Uhrzeit der E-Mail-Zusammenfassung.",
                "Which scheduled reports notify you. Apps without activity are left out; the weekly report arrives from the email digest time on."
              )
            }
          >
            <input type="hidden" name="reportsPresent" value="1" />
            <div class="admCheckGroup">
              <.check_field
                name="reportWeeklyEnabled"
                label={t(assigns, "Wochenbericht (Reviews)", "Weekly report (reviews)")}
                description={
                  t(
                    assigns,
                    "Montags eine Meldung für alle Apps mit Reviews, Bewertungsänderungen oder Incidents.",
                    "On Mondays, one notification for all apps with reviews, rating changes or incidents."
                  )
                }
                checked={@prefs.report_weekly_enabled}
              />
              <.check_field
                name="reportBriefEnabled"
                label={t(assigns, "Daily Executive Brief", "Daily Executive Brief")}
                description={
                  t(
                    assigns,
                    "Täglich eine Meldung mit den auffälligen Apps.",
                    "One daily notification with the notable apps."
                  )
                }
                checked={@prefs.report_brief_enabled}
              />
              <.check_field
                name="reportSalesEnabled"
                label={t(assigns, "Verkaufsberichte", "Sales reports")}
                description={
                  t(
                    assigns,
                    "Neue Wochen- und Monatsberichte unter Verkäufe, zusammengefasst in einer Meldung.",
                    "New weekly and monthly reports under Sales, combined in one notification."
                  )
                }
                checked={@prefs.report_sales_enabled}
              />
            </div>
          </.adm_section>

          <.adm_section
            :if={@apps != []}
            id="muted-apps"
            title={t(assigns, "Apps stummschalten", "Mute apps")}
            description={
              t(
                assigns,
                "Für markierte Apps bekommst du keine Hinweise und Berichte mehr. Zuweisungen, Erwähnungen, Freigaben und Fehler kommen weiterhin.",
                "For checked apps you no longer get updates and reports. Assignments, mentions, approvals and errors still come through."
              )
            }
          >
            <:status>
              <.status_pill :if={MapSet.size(@muted) > 0} tone="warn">
                {t(assigns, "#{MapSet.size(@muted)} stumm", "#{MapSet.size(@muted)} muted")}
              </.status_pill>
            </:status>
            <input type="hidden" name="mutedAppsPresent" value="1" />
            <div class="nfAppGrid">
              <.check_field
                :for={app <- @apps}
                name="mutedApps[]"
                value={app.id}
                label={app.name}
                checked={MapSet.member?(@muted, app.id)}
              />
            </div>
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
                  "Kritisch: alles, bei dem du handeln musst (Zuweisungen, Erwähnungen, Freigaben, Veröffentlichungsfehler, SLA-Überschreitungen, Eskalationen, gestörte Datenabrufe).",
                  "Critical: everything that needs your action (assignments, mentions, approvals, publishing errors, SLA breaches, escalations, failing data imports)."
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
          <div class="stack" id="push-app-devices">
            <p class="fieldHint">
              {t(
                assigns,
                "Geräte mit der MetriOwl-App erhalten Push nach denselben Einstellungen wie Browser.",
                "Devices with the MetriOwl app get push by the same settings as browsers."
              )}
            </p>
            <ul :if={@push_devices != []} class="admList">
              <li :for={device <- @push_devices} id={"push-device-#{device.id}"} class="admRow">
                <span class="admRowTitle">{device.name}</span>
                <span class="admRowMeta">{if device.platform == "android", do: "Android", else: "iOS / iPadOS"}</span>
              </li>
            </ul>
            <p :if={@push_devices == []} class="admHint">
              {t(
                assigns,
                "Noch kein Gerät mit der App für Push angemeldet.",
                "No device with the app registered for push yet."
              )}
            </p>
          </div>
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
