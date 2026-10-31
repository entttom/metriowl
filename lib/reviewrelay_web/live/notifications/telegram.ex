defmodule ReviewRelayWeb.SettingsLive.Telegram do
  @moduledoc """
  Telegram bots and target chats for admins (port of src/app/telegram/page.tsx and the bots/targets routes).
  All writes go through `ReviewRelay.Telegram.Admin`.
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.NotificationsComponents
  alias ReviewRelay.Telegram.Admin
  alias ReviewRelayWeb.{Format, I18n}

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(page_title: "Telegram") |> ReviewRelayWeb.StepUpGuard.assign_state() |> load()}
  end

  defp load(socket) do
    actor = socket.assigns.current_actor
    bots = Admin.bots(actor)
    targets = Admin.targets(actor)
    deliveries = Admin.deliveries_by_target(actor.tenant_id)

    names =
      Map.new(bots, fn bot ->
        {bot.id, if(bot.username in [nil, ""], do: bot.name, else: "#{bot.name} (@#{bot.username})")}
      end)

    by_bot =
      Enum.reduce(targets, %{}, fn target, acc ->
        Map.update(acc, target.bot_id, Map.get(deliveries, target.id, 0), &(&1 + Map.get(deliveries, target.id, 0)))
      end)

    assign(socket,
      bots: bots,
      targets: targets,
      bot_names: names,
      deliveries_by_target: deliveries,
      deliveries_by_bot: by_bot,
      apps_by_target: Admin.apps_by_target(actor.tenant_id)
    )
  end

  @impl true
  def handle_event(event, params, socket) when event in ~w(create_bot update_bot create_target update_target) do
    # Security review finding 4: bot tokens and target chats are outbound credentials/destinations.
    ReviewRelayWeb.StepUpGuard.run(socket, params, &run_event(event, params, &1))
  end

  def handle_event(event, params, socket) when event in ~w(delete_bot delete_target),
    do: run_event(event, params, socket)

  defp run_event(event, params, socket) do
    actor = socket.assigns.current_actor

    result =
      case event do
        "create_bot" -> Admin.create_bot(actor, params)
        "update_bot" -> Admin.update_bot(actor, params)
        "delete_bot" -> Admin.delete_bot(actor, params)
        "create_target" -> Admin.create_target(actor, params)
        "update_target" -> Admin.update_target(actor, params)
        "delete_target" -> Admin.delete_target(actor, params)
      end

    locale = socket.assigns.locale

    case result do
      {:ok, message, detail} ->
        {:noreply,
         socket
         |> put_flash(:info, ReviewRelayWeb.NotificationsLive.Settings.flash(message, detail, locale))
         |> push_navigate(to: "/telegram")}

      {:error, message, detail} ->
        {:noreply,
         socket |> put_flash(:error, ReviewRelayWeb.NotificationsLive.Settings.flash(message, detail, locale)) |> load()}
    end
  end

  defp t(assigns, de, en), do: I18n.tr(assigns.locale, de, en)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title="Telegram"
      description={
        t(
          assigns,
          "Bots und Ziel-Chats für Review-Benachrichtigungen und Freigaben direkt in Telegram.",
          "Bots and target chats for review notifications and approvals right inside Telegram."
        )
      }
    >
      <details class="helpDisclosure">
        <summary>{t(assigns, "So richtest du Telegram ein", "How to set up Telegram")}</summary>
        <div class="helpDisclosureBody">
          <ol>
            <li>
              {t(
                assigns,
                "Erstelle mit @BotFather über /newbot einen Bot und kopiere den Bot-Token.",
                "Create a bot with @BotFather using /newbot and copy the bot token."
              )}
            </li>
            <li>
              {t(
                assigns,
                "Füge den Bot unten hinzu und lade ihn anschließend in den gewünschten Chat oder die Gruppe ein.",
                "Add the bot below, then invite it to the desired chat or group."
              )}
            </li>
            <li>
              {t(
                assigns,
                "Sende /chatid im Ziel-Chat und trage die angezeigte Chat-ID als Ziel ein.",
                "Send /chatid in the target chat and enter the displayed chat ID as a target."
              )}
            </li>
          </ol>
          <p>{t(assigns, "Behandle den Bot-Token wie ein Passwort.", "Treat the bot token like a password.")}</p>
        </div>
      </details>

      <.adm_section id="bots" flush title="Bots">
        <:status>
          <.status_pill tone={if @bots != [], do: "good", else: "neutral"}>
            {if @bots != [],
              do: t(assigns, "Verbunden", "Connected"),
              else: t(assigns, "Nicht eingerichtet", "Not configured")}
          </.status_pill>
        </:status>
        <div :if={@bots != []} class="admList">
          <details :for={bot <- @bots} class="admDisclosure" id={"bot-#{bot.id}"}>
            <% delivered = Map.get(@deliveries_by_bot, bot.id, 0) %>
            <% bot_targets = Enum.count(@targets, &(&1.bot_id == bot.id)) %>
            <summary>
              <span class="admRowMain">
                <span class="admRowTitle">
                  {bot.name}
                  <%= cond do %>
                    <% !bot.enabled -> %>
                      <.status_pill>{t(assigns, "Deaktiviert", "Disabled")}</.status_pill>
                    <% bot.last_error -> %>
                      <.status_pill tone="bad">{t(assigns, "Fehler", "Error")}</.status_pill>
                    <% bot.polling_last_ok_at -> %>
                      <.status_pill tone="good">{t(assigns, "Aktiv", "Active")}</.status_pill>
                    <% true -> %>
                      <.status_pill tone="warn">
                        {t(assigns, "Wartet auf Verbindung", "Waiting for connection")}
                      </.status_pill>
                  <% end %>
                </span>
                <span class="admRowMeta">
                  {if bot.username, do: "@#{bot.username}", else: t(assigns, "Benutzername unbekannt", "Username unknown")} · {if bot.polling_last_ok_at,
                    do:
                      "#{t(assigns, "Letzter Kontakt", "Last contact")} #{Format.date_time(bot.polling_last_ok_at, @locale)}",
                    else: t(assigns, "Noch kein Kontakt", "No contact yet")}
                </span>
              </span>
              <span class="admSummaryEnd">
                <span class="fieldHint">{t(assigns, "Bearbeiten", "Edit")}</span><span class="admChevron" aria-hidden="true"></span>
              </span>
            </summary>
            <div class="admDisclosureBody">
              <details :if={bot.last_error} class="admTech">
                <summary>{t(assigns, "Technische Fehlerdetails", "Technical error details")}</summary>
                <pre>{bot.last_error}</pre>
              </details>
              <form id={"bot-form-#{bot.id}"} phx-submit="update_bot" class="admForm">
                <input type="hidden" name="botId" value={bot.id} />
                <div class="admGrid2">
                  <.field
                    label={t(assigns, "Name", "Name")}
                    error={t(assigns, "Bitte einen Namen eingeben.", "Please enter a name.")}
                  >
                    <input name="name" required maxlength="100" value={bot.name} autocomplete="off" />
                  </.field>
                  <.secret_field
                    locale={@locale}
                    label={t(assigns, "Bot-Token", "Bot token")}
                    name="token"
                    configured
                    placeholder="123456:ABC-…"
                  />
                </div>
                <.check_field
                  name="enabled"
                  label={t(assigns, "Aktiv", "Active")}
                  description={
                    t(
                      assigns,
                      "Deaktivierte Bots senden und empfangen keine Nachrichten.",
                      "Disabled bots neither send nor receive messages."
                    )
                  }
                  checked={bot.enabled}
                />
                <ReviewRelayWeb.SecurityComponents.step_up_fields
                  actor={@current_actor}
                  locale={@locale}
                  active={@step_up_active}
                />
                <div class="admRowActions">
                  <button class="button" type="submit">{t(assigns, "Speichern", "Save")}</button>
                </div>
              </form>
              <div class="admDangerRow admDangerInline">
                <div>
                  <strong>{t(assigns, "Bot löschen", "Delete bot")}</strong>
                  <p class="fieldHint">
                    <%= cond do %>
                      <% delivered > 0 -> %>
                        {t(
                          assigns,
                          "Hat bereits #{delivered} Review(s) zugestellt und kann deshalb nicht gelöscht werden. Deaktiviere den Bot stattdessen – der Zustellverlauf bleibt erhalten.",
                          "Has already delivered #{delivered} review(s), so it cannot be deleted. Disable the bot instead – the delivery history is kept."
                        )}
                      <% bot_targets > 0 -> %>
                        {t(
                          assigns,
                          "Löscht den Bot und seine #{bot_targets} Ziel(e) endgültig.",
                          "Permanently deletes the bot and its #{bot_targets} target(s)."
                        )}
                      <% true -> %>
                        {t(
                          assigns,
                          "Löscht den Bot und seinen gespeicherten Token endgültig.",
                          "Permanently deletes the bot and its stored token."
                        )}
                    <% end %>
                  </p>
                </div>
                <form :if={delivered == 0} id={"bot-delete-#{bot.id}"} phx-submit="delete_bot">
                  <input type="hidden" name="botId" value={bot.id} />
                  <button
                    type="submit"
                    class="button danger"
                    data-confirm={
                      t(
                        assigns,
                        "Telegram-Bot „#{bot.name}“#{if bot_targets > 0, do: " und seine #{bot_targets} Ziel(e)", else: ""} endgültig löschen?",
                        "Permanently delete the Telegram bot “#{bot.name}”#{if bot_targets > 0, do: " and its #{bot_targets} target(s)", else: ""}?"
                      )
                    }
                  >
                    {t(assigns, "Löschen", "Delete")}
                  </button>
                </form>
              </div>
            </div>
          </details>
        </div>
        <.adm_empty :if={@bots == []} title={t(assigns, "Noch kein Bot", "No bot yet")}>
          {t(assigns, "Füge unten deinen ersten Telegram-Bot hinzu.", "Add your first Telegram bot below.")}
        </.adm_empty>
      </.adm_section>

      <form id="bot-create-form" phx-submit="create_bot">
        <.adm_section id="add-bot" title={t(assigns, "Bot hinzufügen", "Add bot")}>
          <:footer><button class="button" type="submit">{t(assigns, "Bot speichern", "Save bot")}</button></:footer>
          <div class="admGrid2">
            <.field
              label={t(assigns, "Name", "Name")}
              error={t(assigns, "Bitte einen Namen eingeben.", "Please enter a name.")}
            >
              <input name="name" required maxlength="100" placeholder="ReviewRelay Bot" autocomplete="off" />
            </.field>
            <.field
              label={t(assigns, "Bot-Token", "Bot token")}
              hint={t(assigns, "Von @BotFather. Wird verschlüsselt gespeichert.", "From @BotFather. Stored encrypted.")}
              error={t(assigns, "Bitte den Bot-Token einfügen.", "Please paste the bot token.")}
            >
              <input
                name="token"
                type="password"
                required
                autocomplete="off"
                spellcheck="false"
                placeholder="123456:ABC-…"
              />
            </.field>
          </div>
          <ReviewRelayWeb.SecurityComponents.step_up_fields
            actor={@current_actor}
            locale={@locale}
            active={@step_up_active}
          />
        </.adm_section>
      </form>

      <.adm_section
        id="targets"
        flush
        title={t(assigns, "Ziele", "Targets")}
        description={
          t(
            assigns,
            "Ein Ziel ist ein Chat oder eine Gruppe, in die Reviews gesendet werden. Apps ohne eigenes Ziel nutzen das Standardziel.",
            "A target is a chat or group that receives reviews. Apps without their own target use the default target."
          )
        }
      >
        <div :if={@targets != []} class="admList">
          <details :for={target <- @targets} class="admDisclosure" id={"target-#{target.id}"}>
            <% delivered = Map.get(@deliveries_by_target, target.id, 0) %>
            <% assigned = Map.get(@apps_by_target, target.id, 0) %>
            <summary>
              <span class="admRowMain">
                <span class="admRowTitle">
                  {target.name}
                  <.status_pill :if={target.is_default} tone="info">{t(assigns, "Standard", "Default")}</.status_pill>
                  <.status_pill :if={!target.enabled}>{t(assigns, "Deaktiviert", "Disabled")}</.status_pill>
                </span>
                <span class="admRowMeta">
                  {Map.get(@bot_names, target.bot_id) || t(assigns, "Unbekannter Bot", "Unknown bot")} · Chat
                  <span class="admMono">{target.chat_id}</span>
                  · {if target.allowed_user_ids,
                    do: t(assigns, "Nur Benutzer #{target.allowed_user_ids}", "Only users #{target.allowed_user_ids}"),
                    else: t(assigns, "Alle im Chat dürfen handeln", "Everyone in the chat may act")}
                </span>
              </span>
              <span class="admSummaryEnd">
                <span class="fieldHint">{t(assigns, "Bearbeiten", "Edit")}</span><span class="admChevron" aria-hidden="true"></span>
              </span>
            </summary>
            <div class="admDisclosureBody">
              <form id={"target-form-#{target.id}"} phx-submit="update_target" class="admForm">
                <input type="hidden" name="targetId" value={target.id} />
                <div class="admGrid2">
                  <.field label="Bot">
                    <select name="botId" required>
                      <option :for={bot <- @bots} value={bot.id} selected={bot.id == target.bot_id}>
                        {@bot_names[bot.id]}
                      </option>
                    </select>
                  </.field>
                  <.field
                    label={t(assigns, "Name", "Name")}
                    error={t(assigns, "Bitte einen Namen eingeben.", "Please enter a name.")}
                  >
                    <input name="name" required maxlength="100" value={target.name} autocomplete="off" />
                  </.field>
                  <.field
                    label={t(assigns, "Chat- oder Gruppen-ID", "Chat or group ID")}
                    error={
                      t(assigns, "Nur Ziffern, ggf. mit führendem Minus.", "Digits only, optionally with a leading minus.")
                    }
                  >
                    <input
                      name="chatId"
                      required
                      pattern="-?[0-9]+"
                      inputmode="numeric"
                      value={target.chat_id}
                      autocomplete="off"
                      class="admMono"
                    />
                  </.field>
                  <.field
                    label={t(assigns, "Berechtigte Telegram-User-IDs", "Allowed Telegram user IDs")}
                    optional={t(assigns, "optional", "optional")}
                    hint={
                      t(assigns, "Kommagetrennt. Leer = alle im Chat.", "Comma-separated. Blank = everyone in the chat.")
                    }
                  >
                    <input
                      name="allowedUserIds"
                      value={target.allowed_user_ids || ""}
                      placeholder="123456789, 987654321"
                      autocomplete="off"
                      class="admMono"
                    />
                  </.field>
                </div>
                <div class="admCheckGroup">
                  <.check_field
                    name="isDefault"
                    label={t(assigns, "Als Standardziel verwenden", "Use as default target")}
                    description={
                      t(assigns, "Apps ohne eigenes Ziel senden hierhin.", "Apps without their own target send here.")
                    }
                    checked={target.is_default}
                  />
                  <.check_field
                    name="enabled"
                    label={t(assigns, "Aktiv", "Active")}
                    description={
                      t(
                        assigns,
                        "Deaktivierte Ziele erhalten keine Reviews; Aktionen aus diesem Chat werden abgelehnt.",
                        "Disabled targets receive no reviews; actions from this chat are rejected."
                      )
                    }
                    checked={target.enabled}
                  />
                </div>
                <ReviewRelayWeb.SecurityComponents.step_up_fields
                  actor={@current_actor}
                  locale={@locale}
                  active={@step_up_active}
                />
                <div class="admRowActions">
                  <button class="button" type="submit">{t(assigns, "Speichern", "Save")}</button>
                </div>
              </form>
              <div class="admDangerRow admDangerInline">
                <div>
                  <strong>{t(assigns, "Ziel löschen", "Delete target")}</strong>
                  <p class="fieldHint">
                    <%= cond do %>
                      <% delivered > 0 -> %>
                        {t(
                          assigns,
                          "Hat bereits #{delivered} Review(s) erhalten und kann deshalb nicht gelöscht werden. Deaktiviere das Ziel stattdessen – der Zustellverlauf bleibt erhalten.",
                          "Has already received #{delivered} review(s), so it cannot be deleted. Disable the target instead – the delivery history is kept."
                        )}
                      <% assigned > 0 -> %>
                        {t(
                          assigns,
                          "#{assigned} App(s) verwenden dieses Ziel und nutzen danach das Standardziel.",
                          "#{assigned} app(s) use this target and will fall back to the default target."
                        )}
                      <% true -> %>
                        {t(assigns, "Entfernt das Ziel endgültig.", "Permanently removes the target.")}
                    <% end %>
                  </p>
                </div>
                <form :if={delivered == 0} id={"target-delete-#{target.id}"} phx-submit="delete_target">
                  <input type="hidden" name="targetId" value={target.id} />
                  <button
                    type="submit"
                    class="button danger"
                    data-confirm={
                      t(
                        assigns,
                        "Telegram-Ziel „#{target.name}“ endgültig löschen?",
                        "Permanently delete the Telegram target “#{target.name}”?"
                      )
                    }
                  >
                    {t(assigns, "Löschen", "Delete")}
                  </button>
                </form>
              </div>
            </div>
          </details>
        </div>
        <.adm_empty :if={@targets == []} title={t(assigns, "Noch kein Ziel", "No target yet")}>
          {if @bots != [],
            do:
              t(
                assigns,
                "Lege unten einen Ziel-Chat für Benachrichtigungen an.",
                "Add a target chat for notifications below."
              ),
            else: t(assigns, "Füge zuerst einen Bot hinzu.", "Add a bot first.")}
        </.adm_empty>
      </.adm_section>

      <form id="target-create-form" phx-submit="create_target">
        <.adm_section id="add-target" title={t(assigns, "Ziel hinzufügen", "Add target")}>
          <:footer>
            <button class="button" type="submit" disabled={@bots == []}>{t(assigns, "Ziel speichern", "Save target")}</button>
          </:footer>
          <div :if={@bots == []} class="notice warn">
            <strong>{t(assigns, "Zuerst einen Bot hinzufügen", "Add a bot first")}</strong>
            <p>{t(assigns, "Ziele werden über einen Bot angesprochen.", "Targets are reached through a bot.")}</p>
          </div>
          <div class="admGrid2">
            <.field label="Bot" error={t(assigns, "Bitte einen Bot auswählen.", "Please select a bot.")}>
              <select name="botId" required disabled={@bots == []}>
                <option value="" disabled selected={length(@bots) != 1}>{t(assigns, "Bot auswählen", "Select bot")}</option>
                <option :for={bot <- @bots} value={bot.id} selected={length(@bots) == 1}>{@bot_names[bot.id]}</option>
              </select>
            </.field>
            <.field
              label={t(assigns, "Name", "Name")}
              error={t(assigns, "Bitte einen Namen eingeben.", "Please enter a name.")}
            >
              <input
                name="name"
                required
                maxlength="100"
                placeholder={t(assigns, "z. B. Support-Team", "e.g. Support team")}
                autocomplete="off"
              />
            </.field>
            <.field
              label={t(assigns, "Chat- oder Gruppen-ID", "Chat or group ID")}
              hint={
                t(
                  assigns,
                  "Mit /chatid im Ziel-Chat abrufen. Gruppen-IDs beginnen mit -100.",
                  "Get it with /chatid in the target chat. Group IDs start with -100."
                )
              }
              error={t(assigns, "Nur Ziffern, ggf. mit führendem Minus.", "Digits only, optionally with a leading minus.")}
            >
              <input
                name="chatId"
                required
                pattern="-?[0-9]+"
                inputmode="numeric"
                placeholder="-1001234567890"
                autocomplete="off"
                class="admMono"
              />
            </.field>
            <.field
              label={t(assigns, "Berechtigte Telegram-User-IDs", "Allowed Telegram user IDs")}
              optional={t(assigns, "optional", "optional")}
              hint={
                t(
                  assigns,
                  "Kommagetrennt. Für Gruppen empfohlen, damit nur diese Personen Aktionen auslösen können.",
                  "Comma-separated. Recommended for groups so only these people can trigger actions."
                )
              }
            >
              <input name="allowedUserIds" placeholder="123456789, 987654321" autocomplete="off" class="admMono" />
            </.field>
          </div>
          <.check_field
            name="isDefault"
            label={t(assigns, "Als Standardziel verwenden", "Use as default target")}
            description={t(assigns, "Apps ohne eigenes Ziel senden hierhin.", "Apps without their own target send here.")}
          />
          <ReviewRelayWeb.SecurityComponents.step_up_fields
            actor={@current_actor}
            locale={@locale}
            active={@step_up_active}
          />
        </.adm_section>
      </form>
    </Layouts.settings>
    """
  end
end
