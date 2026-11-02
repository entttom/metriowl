defmodule ReviewRelayWeb.SettingsLive.Delivery do
  @moduledoc """
  Workspace delivery settings for admins (port of src/app/settings/delivery/page.tsx with the smtp, test-email and
  web-push routes). `/settings/delivery` is the overview with one row per channel; `/settings/delivery/email` holds
  SMTP and the test email, `/settings/delivery/push` the Web Push (VAPID) set-up and on/off. Saving stays on the
  channel's page.
  """
  use ReviewRelayWeb, :live_view

  require Ash.Query
  alias ReviewRelay.Notifications.{Mailer, Notification, PushSubscription, SmtpSettings, WebPush}
  alias ReviewRelay.Tenancy
  alias ReviewRelayWeb.I18n

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: dgettext("notifications", "Email & push"))
     |> ReviewRelayWeb.StepUpGuard.assign_state()
     |> load()}
  end

  @impl true
  def handle_params(_params, _uri, socket),
    do: {:noreply, assign(socket, :page_title, page_title(socket.assigns))}

  defp page_title(%{live_action: :email} = assigns), do: t(assigns, "E-Mail-Versand", "Email delivery")

  defp page_title(%{live_action: :push} = assigns),
    do: t(assigns, "Browser-Push (Arbeitsbereich)", "Browser push (workspace)")

  defp page_title(assigns), do: t(assigns, "E-Mail & Push", "Email & push")

  # The page a save returns to: the channel's own page.
  defp page_path(:email), do: ~p"/settings/delivery/email"
  defp page_path(:push), do: ~p"/settings/delivery/push"
  defp page_path(_index), do: ~p"/settings/delivery"

  defp load(socket) do
    actor = socket.assigns.current_actor

    assign(socket,
      smtp: Mailer.settings(actor.tenant_id),
      web_push: WebPush.settings(actor.tenant_id),
      subscriptions: Ash.count!(PushSubscription, Tenancy.opts(actor)),
      failed_emails: Notification |> Ash.Query.filter(email_status == "error") |> Ash.count!(Tenancy.opts(actor))
    )
  end

  @impl true
  def handle_event("save_smtp", params, socket) do
    # Security review finding 4: the SMTP server is an outbound destination with credentials.
    ReviewRelayWeb.StepUpGuard.run(socket, params, fn socket ->
      socket.assigns.current_actor |> SmtpSettings.save(params) |> respond(socket)
    end)
  end

  def handle_event("test_email", params, socket) do
    socket.assigns.current_actor |> SmtpSettings.test_email(params["to"]) |> respond(socket, false)
  end

  def handle_event("generate_vapid", params, socket) do
    subject = params |> Map.get("subject", "") |> to_string() |> String.trim()
    actor = socket.assigns.current_actor

    if subject == "" do
      {:error, ReviewRelay.UserError.new("Bitte einen VAPID-Kontakt angeben.", "Please provide a VAPID contact."),
       ReviewRelay.UserError.new(
         "Zum Beispiel mailto:admin@example.com oder https://example.com.",
         "For example mailto:admin@example.com or https://example.com."
       )}
      |> respond(socket)
    else
      case WebPush.generate(actor, subject) do
        {:ok, _key} ->
          ReviewRelay.Audit.log(actor.tenant_id, "push.settings_updated",
            entity_type: "web_push_settings",
            entity_id: "1",
            actor: actor,
            detail: %{action: "generate", subject: subject}
          )

          respond(
            {:ok,
             ReviewRelay.UserError.new(
               "Neue Web-Push-Schlüssel wurden erzeugt und Web Push wurde aktiviert.",
               "New Web Push keys were generated and Web Push was enabled."
             ), nil},
            socket
          )

        {:error, %ReviewRelay.UserError{} = error} ->
          respond({:error, error, nil}, socket)

        {:error, _} ->
          respond({:error, database_error(), nil}, socket)
      end
    end
  end

  def handle_event("toggle_push", params, socket) do
    actor = socket.assigns.current_actor
    enabled = params["enabled"] == "1"

    case WebPush.set_enabled(actor, enabled) do
      :ok ->
        ReviewRelay.Audit.log(actor.tenant_id, "push.settings_updated",
          entity_type: "web_push_settings",
          entity_id: "1",
          actor: actor,
          detail: %{action: "toggle", enabled: enabled}
        )

        message =
          if enabled,
            do: ReviewRelay.UserError.new("Web Push wurde aktiviert.", "Web Push was enabled."),
            else: ReviewRelay.UserError.new("Web Push wurde deaktiviert.", "Web Push was disabled.")

        respond({:ok, message, nil}, socket)

      {:error, %ReviewRelay.UserError{} = error} ->
        respond(
          {:error, error,
           ReviewRelay.UserError.new("Bitte zuerst VAPID-Schlüssel erzeugen.", "Please generate VAPID keys first.")},
          socket
        )

      {:error, _} ->
        respond({:error, database_error(), nil}, socket)
    end
  end

  defp database_error,
    do: ReviewRelay.UserError.new("Die Datenbankoperation ist fehlgeschlagen.", "The database operation failed.")

  defp respond(result, socket, navigate \\ true)

  defp respond({:ok, message, detail}, socket, navigate) do
    socket =
      put_flash(socket, :info, ReviewRelayWeb.NotificationsLive.Settings.flash(message, detail, socket.assigns.locale))

    {:noreply, if(navigate, do: push_navigate(socket, to: page_path(socket.assigns.live_action)), else: load(socket))}
  end

  defp respond({:error, message, detail}, socket, _navigate),
    do:
      {:noreply,
       put_flash(
         socket,
         :error,
         ReviewRelayWeb.NotificationsLive.Settings.flash(message, detail, socket.assigns.locale)
       )}

  defp t(assigns, de, en), do: I18n.tr(assigns.locale, de, en)

  defp back(assigns), do: %{href: ~p"/settings/delivery", label: t(assigns, "E-Mail & Push", "Email & push")}

  defp join_meta(parts), do: parts |> Enum.filter(&(is_binary(&1) and &1 != "")) |> Enum.join(" · ")

  defp failed_emails_label(assigns) do
    if assigns.failed_emails == 1,
      do: t(assigns, "1 fehlgeschlagene E-Mail-Zustellung", "1 failed email delivery"),
      else:
        t(
          assigns,
          "#{assigns.failed_emails} fehlgeschlagene E-Mail-Zustellungen",
          "#{assigns.failed_emails} failed email deliveries"
        )
  end

  defp subscriptions_label(assigns) do
    if assigns.subscriptions == 1,
      do: t(assigns, "1 registrierter Browser", "1 registered browser"),
      else: t(assigns, "#{assigns.subscriptions} registrierte Browser", "#{assigns.subscriptions} registered browsers")
  end

  # "smtp.example.com:587 · noreply@example.com · 2 failed email deliveries"
  defp email_meta(%{smtp: nil} = assigns),
    do: t(assigns, "Noch kein SMTP-Server eingerichtet.", "No SMTP server set up yet.")

  defp email_meta(%{smtp: smtp} = assigns) do
    join_meta([
      smtp.host && "#{smtp.host}:#{smtp.port}",
      smtp.from_email,
      assigns.failed_emails > 0 && failed_emails_label(assigns)
    ])
  end

  # "1 registered browser · mailto:admin@example.com"
  defp push_meta(%{web_push: nil} = assigns),
    do: t(assigns, "Noch keine VAPID-Schlüssel erzeugt.", "No VAPID keys generated yet.")

  defp push_meta(%{web_push: web_push} = assigns), do: join_meta([subscriptions_label(assigns), web_push.subject])

  defp admin_email(assigns), do: (assigns.current_actor.user && assigns.current_actor.user.email) || ""

  attr :smtp, :any, required: true
  attr :failed_emails, :integer, required: true
  attr :locale, :string, required: true

  defp smtp_status(assigns) do
    ~H"""
    <%= cond do %>
      <% @smtp && @smtp.enabled && @failed_emails > 0 -> %>
        <.status_pill tone="warn">{t(assigns, "Aktiv · Zustellfehler", "Active · delivery errors")}</.status_pill>
      <% @smtp && @smtp.enabled -> %>
        <.status_pill tone="good">{t(assigns, "Aktiv", "Active")}</.status_pill>
      <% @smtp -> %>
        <.status_pill>{t(assigns, "Deaktiviert", "Disabled")}</.status_pill>
      <% true -> %>
        <.status_pill>{t(assigns, "Nicht eingerichtet", "Not configured")}</.status_pill>
    <% end %>
    """
  end

  attr :web_push, :any, required: true
  attr :locale, :string, required: true

  defp push_status(assigns) do
    ~H"""
    <.status_pill :if={@web_push} tone={if @web_push.enabled, do: "good", else: "warn"}>
      {if @web_push.enabled, do: t(assigns, "Aktiv", "Active"), else: t(assigns, "Deaktiviert", "Disabled")}
    </.status_pill>
    <.status_pill :if={!@web_push}>{t(assigns, "Nicht eingerichtet", "Not configured")}</.status_pill>
    """
  end

  @impl true
  def render(%{live_action: :email} = assigns) do
    assigns = assign(assigns, :admin_email, admin_email(assigns))

    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={t(assigns, "E-Mail-Versand", "Email delivery")}
      description={
        t(
          assigns,
          "SMTP-Server für den ganzen Arbeitsbereich und eine Test-E-Mail, die ihn prüft.",
          "SMTP server for the whole workspace, plus a test email that verifies it."
        )
      }
      back={back(assigns)}
    >
      <form id="smtp-form" phx-submit="save_smtp" class="admForm admStack">
        <.adm_section
          id="smtp"
          title={t(assigns, "E-Mail-Versand (SMTP)", "Email delivery (SMTP)")}
          description={
            t(assigns, "Gilt für alle Benutzer dieses Arbeitsbereichs.", "Applies to all users of this workspace.")
          }
        >
          <:status><.smtp_status smtp={@smtp} failed_emails={@failed_emails} locale={@locale} /></:status>
          <div :if={@failed_emails > 0} class="notice warn">
            <strong>{failed_emails_label(assigns)}</strong>
            <p>
              {t(
                assigns,
                "Prüfe die Zugangsdaten und sende unten eine Test-E-Mail.",
                "Check the credentials and send a test email below."
              )}
            </p>
          </div>
          <.check_field
            name="enabled"
            label={t(assigns, "E-Mail-Versand aktiv", "Enable email delivery")}
            checked={(@smtp && @smtp.enabled) || false}
          />
          <div class="admGrid2">
            <.field
              label={t(assigns, "SMTP-Server", "SMTP host")}
              error={t(assigns, "Bitte den Server angeben.", "Please enter the host.")}
            >
              <input
                name="host"
                required
                value={(@smtp && @smtp.host) || ""}
                placeholder="smtp.example.com"
                autocomplete="off"
                spellcheck="false"
              />
            </.field>
            <.field
              label="Port"
              hint={t(assigns, "Üblich: 587 (STARTTLS) oder 465 (TLS).", "Usually 587 (STARTTLS) or 465 (TLS).")}
              error={t(assigns, "1 bis 65535.", "1 to 65535.")}
            >
              <input
                type="number"
                inputmode="numeric"
                name="port"
                min="1"
                max="65535"
                required
                value={(@smtp && @smtp.port) || 587}
              />
            </.field>
          </div>
          <.check_field
            name="secure"
            label={t(assigns, "Direktes TLS/SSL", "Direct TLS/SSL")}
            description={
              t(
                assigns,
                "Für Port 465. Bei 587 deaktiviert lassen (STARTTLS).",
                "For port 465. Leave off for 587 (STARTTLS)."
              )
            }
            checked={(@smtp && @smtp.secure) || false}
          />
          <div class="admGrid2">
            <.field label={t(assigns, "Benutzername", "Username")} optional={t(assigns, "optional", "optional")}>
              <input name="username" value={(@smtp && @smtp.username) || ""} autocomplete="off" spellcheck="false" />
            </.field>
            <.secret_field
              locale={@locale}
              label={t(assigns, "Passwort", "Password")}
              name="password"
              configured={@smtp != nil and @smtp.password_encrypted not in [nil, ""]}
              clear_name="clearPassword"
              clear_label={t(assigns, "Gespeichertes Passwort entfernen", "Remove stored password")}
            />
          </div>
          <div class="admGrid2">
            <.field
              label={t(assigns, "Absendername", "From name")}
              error={t(assigns, "Bitte einen Namen angeben.", "Please enter a name.")}
            >
              <input name="fromName" required value={(@smtp && @smtp.from_name) || "ReviewRelay"} />
            </.field>
            <.field
              label={t(assigns, "Absender-E-Mail", "From email")}
              error={t(assigns, "Bitte eine gültige E-Mail-Adresse eingeben.", "Please enter a valid email address.")}
            >
              <input type="email" name="fromEmail" required value={(@smtp && @smtp.from_email) || ""} autocomplete="off" />
            </.field>
          </div>
          <.field
            label={t(assigns, "ReviewRelay-Adresse (Basis-URL)", "ReviewRelay address (base URL)")}
            hint={
              t(
                assigns,
                "Für direkte Links in E-Mails, z. B. https://reviews.example.com",
                "For direct links in emails, e.g. https://reviews.example.com"
              )
            }
            error={
              t(
                assigns,
                "Bitte eine vollständige URL mit https:// eingeben.",
                "Please enter a full URL including https://."
              )
            }
          >
            <input
              type="url"
              name="baseUrl"
              value={(@smtp && @smtp.base_url) || ""}
              placeholder="https://reviews.example.com"
              autocomplete="off"
              spellcheck="false"
            />
          </.field>
          <ReviewRelayWeb.SecurityComponents.step_up_fields
            actor={@current_actor}
            locale={@locale}
            active={@step_up_active}
          />
        </.adm_section>

        <div class="admSaveBar">
          <button class="button" type="submit">{t(assigns, "SMTP speichern", "Save SMTP")}</button>
        </div>
      </form>

      <form id="test-email-form" phx-submit="test_email">
        <.adm_section
          id="test-email"
          title={t(assigns, "Test-E-Mail", "Test email")}
          description={
            t(
              assigns,
              "Prüft die gespeicherte SMTP-Konfiguration mit einer echten E-Mail.",
              "Verifies the saved SMTP configuration with a real email."
            )
          }
        >
          <:status :if={!(@smtp && @smtp.enabled)}>
            <.status_pill>{t(assigns, "Erst nach SMTP-Einrichtung", "After SMTP setup")}</.status_pill>
          </:status>
          <:footer>
            <button class="button secondary" type="submit" disabled={!(@smtp && @smtp.enabled)}>{t(
              assigns,
              "Test-E-Mail senden",
              "Send test email"
            )}</button>
          </:footer>
          <.field
            label={t(assigns, "Empfänger", "Recipient")}
            hint={
              if !(@smtp && @smtp.enabled),
                do:
                  t(
                    assigns,
                    "Erst verfügbar, wenn der E-Mail-Versand aktiv und gespeichert ist.",
                    "Available once email delivery is enabled and saved."
                  )
            }
            error={t(assigns, "Bitte eine gültige E-Mail-Adresse eingeben.", "Please enter a valid email address.")}
          >
            <input type="email" name="to" required value={@admin_email} autocomplete="email" />
          </.field>
        </.adm_section>
      </form>
    </Layouts.settings>
    """
  end

  def render(%{live_action: :push} = assigns) do
    assigns = assign(assigns, :admin_email, admin_email(assigns))

    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={t(assigns, "Browser-Push (Arbeitsbereich)", "Browser push (workspace)")}
      description={
        t(
          assigns,
          "Push-Infrastruktur (VAPID) für unterstützte Browser und installierte Web-Apps. Jede Person aktiviert Push danach auf ihrem Gerät.",
          "Push infrastructure (VAPID) for supported browsers and installed web apps. Each person then enables push on their device."
        )
      }
      back={back(assigns)}
    >
      <:actions><.push_status web_push={@web_push} locale={@locale} /></:actions>

      <.adm_section :if={@web_push} id="web-push" title={t(assigns, "Status", "Status")}>
        <form id="push-toggle-form" phx-submit="toggle_push" class="admDangerRow">
          <div>
            <.check_field
              name="enabled"
              label={t(assigns, "Browser-Push aktiv", "Enable browser push")}
              description={subscriptions_label(assigns)}
              checked={@web_push.enabled}
            />
          </div>
          <button class="button" type="submit">{t(assigns, "Status speichern", "Save status")}</button>
        </form>
        <div :if={@web_push.enabled} class="notice info admNoticeRow">
          <p>
            {t(
              assigns,
              "Die Berechtigungsabfrage erscheint erst, wenn du Push auf deinem Gerät aktivierst. Das macht jede Person selbst unter „Meine Benachrichtigungen“.",
              "The browser asks for permission only once you enable push on your device. Each person does this under “My notifications”."
            )}
          </p>
          <.link id="push-device-link" class="button secondary sm" navigate="/notification-settings#push-device">{t(
            assigns,
            "Push auf diesem Gerät aktivieren",
            "Enable push on this device"
          )}</.link>
        </div>
      </.adm_section>

      <form id="push-generate-form" phx-submit="generate_vapid">
        <.adm_section
          id="push-setup"
          title={if @web_push, do: t(assigns, "Neu einrichten", "Reconfigure"), else: t(assigns, "Einrichten", "Set up")}
        >
          <:footer>
            <button :if={@web_push} class="button secondary danger" type="submit">{t(
              assigns,
              "Browser-Push neu einrichten",
              "Reconfigure browser push"
            )}</button>
            <button :if={!@web_push} class="button" type="submit">{t(
              assigns,
              "Browser-Push einrichten",
              "Set up browser push"
            )}</button>
          </:footer>
          <.field
            label={t(assigns, "Kontaktadresse", "Contact address")}
            hint={
              t(
                assigns,
                "Wird an Push-Dienste übermittelt, z. B. mailto:admin@example.com",
                "Sent to push services, e.g. mailto:admin@example.com"
              )
            }
            error={t(assigns, "Bitte eine Kontaktadresse angeben.", "Please enter a contact address.")}
          >
            <input
              name="subject"
              required
              value={(@web_push && @web_push.subject) || if(@admin_email != "", do: "mailto:#{@admin_email}", else: "")}
              placeholder="mailto:admin@example.com"
              autocomplete="off"
              spellcheck="false"
            />
          </.field>
          <div :if={@web_push} class="notice warn">
            <strong>{t(assigns, "Achtung", "Heads-up")}</strong>
            <p>
              {t(
                assigns,
                "Eine Neueinrichtung erzeugt neue Schlüssel. Alle Benutzer müssen Push in ihren Browsern danach erneut aktivieren.",
                "Reconfiguring creates new keys. All users must enable push in their browsers again afterwards."
              )}
            </p>
          </div>
        </.adm_section>
      </form>
    </Layouts.settings>
    """
  end

  def render(assigns) do
    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={t(assigns, "E-Mail & Push", "Email & push")}
      description={
        t(
          assigns,
          "Versandwege für den ganzen Arbeitsbereich. Was jede Person erhält, legt sie selbst unter „Meine Benachrichtigungen“ fest.",
          "Delivery channels for the whole workspace. What each person receives is set by them under “My notifications”."
        )
      }
    >
      <:actions>
        <.link class="button secondary" navigate="/notification-settings">{t(
          assigns,
          "Meine Benachrichtigungen",
          "My notifications"
        )}</.link>
      </:actions>

      <.adm_section
        id="delivery-channels"
        flush
        title={t(assigns, "Versandwege", "Delivery channels")}
        description={t(assigns, "Zum Einrichten einen Versandweg öffnen.", "Open a channel to set it up.")}
      >
        <div class="admList">
          <.link_row id="channel-email" navigate={~p"/settings/delivery/email"}>
            <:title>{t(assigns, "E-Mail-Versand (SMTP)", "Email delivery (SMTP)")}</:title>
            <:meta>{email_meta(assigns)}</:meta>
            <:status><.smtp_status smtp={@smtp} failed_emails={@failed_emails} locale={@locale} /></:status>
          </.link_row>
          <.link_row id="channel-push" navigate={~p"/settings/delivery/push"}>
            <:title>{t(assigns, "Browser-Push (Arbeitsbereich)", "Browser push (workspace)")}</:title>
            <:meta>{push_meta(assigns)}</:meta>
            <:status><.push_status web_push={@web_push} locale={@locale} /></:status>
          </.link_row>
        </div>
      </.adm_section>
    </Layouts.settings>
    """
  end
end
