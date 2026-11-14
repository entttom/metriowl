defmodule ReviewRelayWeb.SettingsLive.Telegram do
  @moduledoc """
  Telegram bots and target chats for admins (port of src/app/telegram/page.tsx and the bots/targets routes).
  `/telegram` lists the bots and targets (and adds new ones), `/telegram/bots/:id` and `/telegram/targets/:id` are the
  pages of one bot or target (edit, delete). All writes go through `ReviewRelay.Telegram.Admin`.
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.NotificationsComponents
  alias ReviewRelay.Telegram.Admin
  alias ReviewRelayWeb.{Format, I18n}
  alias ReviewRelayWeb.NotificationsLive.Settings

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: "Telegram", entry_id: nil, bot: nil, target: nil)
     |> ReviewRelayWeb.StepUpGuard.assign_state()
     |> load()}
  end

  @impl true
  def handle_params(%{"id" => id}, _uri, socket) do
    socket = socket |> assign(entry_id: id) |> pick()

    case socket.assigns do
      %{bot: %{name: name}} -> {:noreply, assign(socket, page_title: name)}
      %{target: %{name: name}} -> {:noreply, assign(socket, page_title: name)}
      _ -> raise ReviewRelayWeb.NotificationsLive.NotFoundError
    end
  end

  def handle_params(_params, _uri, socket),
    do: {:noreply, socket |> assign(entry_id: nil, page_title: "Telegram") |> pick()}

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

  # The bot or target of the subpage (`/telegram/bots/:id`, `/telegram/targets/:id`) from the loaded lists.
  defp pick(%{assigns: %{entry_id: id, live_action: :bot}} = socket) when is_binary(id) do
    bot = Enum.find(socket.assigns.bots, &(&1.id == id))

    assign(socket,
      bot: bot,
      target: nil,
      delivered: bot && Map.get(socket.assigns.deliveries_by_bot, bot.id, 0),
      bot_targets: bot && Enum.count(socket.assigns.targets, &(&1.bot_id == bot.id))
    )
  end

  defp pick(%{assigns: %{entry_id: id, live_action: :target}} = socket) when is_binary(id) do
    target = Enum.find(socket.assigns.targets, &(&1.id == id))

    assign(socket,
      bot: nil,
      target: target,
      delivered: target && Map.get(socket.assigns.deliveries_by_target, target.id, 0),
      assigned: target && Map.get(socket.assigns.apps_by_target, target.id, 0)
    )
  end

  defp pick(socket), do: assign(socket, bot: nil, target: nil)

  @impl true
  def handle_event(event, params, socket) when event in ~w(create_bot update_bot create_target update_target) do
    # Security review finding 4: bot tokens and target chats are outbound credentials/destinations.
    ReviewRelayWeb.StepUpGuard.run(socket, params, &run_event(event, params, &1))
  end

  def handle_event(event, params, socket) when event in ~w(delete_bot delete_target),
    do: run_event(event, params, socket)

  # The test message stays on the target page; its result comes as a flash.
  def handle_event("send_test", params, socket) do
    locale = socket.assigns.locale

    {kind, message, detail} =
      case Admin.send_test_message(socket.assigns.current_actor, params, locale) do
        {:ok, message, detail} -> {:info, message, detail}
        {:error, message, detail} -> {:error, message, detail}
      end

    {:noreply, socket |> put_flash(kind, Settings.flash(message, detail, locale)) |> load() |> pick()}
  end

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
      # Saving a bot or target stays on its page.
      {:ok, message, detail} when event in ~w(update_bot update_target) ->
        {:noreply,
         socket
         |> put_flash(:info, Settings.flash(message, detail, locale))
         |> load()
         |> pick()
         |> leave_if_gone()}

      {:ok, message, detail} ->
        {:noreply,
         socket
         |> put_flash(:info, Settings.flash(message, detail, locale))
         |> push_navigate(to: "/telegram")}

      {:error, message, detail} ->
        {:noreply,
         socket
         |> put_flash(:error, Settings.flash(message, detail, locale))
         |> load()
         |> pick()
         |> leave_if_gone()}
    end
  end

  # The bot or target of this subpage was removed meanwhile (other tab, other admin): back to the list.
  defp leave_if_gone(%{assigns: %{live_action: action, bot: nil, target: nil}} = socket) when action in [:bot, :target],
    do: push_navigate(socket, to: "/telegram")

  defp leave_if_gone(socket), do: socket

  defp t(assigns, de, en), do: I18n.tr(assigns.locale, de, en)

  attr :bot, :map, required: true
  attr :locale, :string, required: true

  defp bot_status(assigns) do
    ~H"""
    <%= cond do %>
      <% !@bot.enabled -> %>
        <.status_pill>{t(assigns, "Deaktiviert", "Disabled")}</.status_pill>
      <% @bot.last_error -> %>
        <.status_pill tone="bad">{t(assigns, "Fehler", "Error")}</.status_pill>
      <% @bot.polling_last_ok_at -> %>
        <.status_pill tone="good">{t(assigns, "Aktiv", "Active")}</.status_pill>
      <% true -> %>
        <.status_pill tone="warn">{t(assigns, "Wartet auf Verbindung", "Waiting for connection")}</.status_pill>
    <% end %>
    """
  end

  attr :target, :map, required: true
  attr :locale, :string, required: true

  defp target_status(assigns) do
    ~H"""
    <.status_pill :if={@target.is_default} tone="info">{t(assigns, "Standard", "Default")}</.status_pill>
    <.status_pill :if={!@target.enabled}>{t(assigns, "Deaktiviert", "Disabled")}</.status_pill>
    """
  end

  # "@username · Last contact …" of a bot.
  defp bot_meta(bot, assigns) do
    username = if bot.username, do: "@#{bot.username}", else: t(assigns, "Benutzername unbekannt", "Username unknown")

    contact =
      if bot.polling_last_ok_at,
        do:
          "#{t(assigns, "Letzter Kontakt", "Last contact")} #{Format.date_time(bot.polling_last_ok_at, assigns.locale)}",
        else: t(assigns, "Noch kein Kontakt", "No contact yet")

    "#{username} · #{contact}"
  end

  defp bot_name(target, assigns),
    do: Map.get(assigns.bot_names, target.bot_id) || t(assigns, "Unbekannter Bot", "Unknown bot")

  defp allowed_users(target, assigns) do
    if target.allowed_user_ids,
      do: t(assigns, "Nur Benutzer #{target.allowed_user_ids}", "Only users #{target.allowed_user_ids}"),
      else: t(assigns, "Alle im Chat dürfen handeln", "Everyone in the chat may act")
  end

  defp back(_assigns), do: %{href: ~p"/telegram", label: "Telegram"}

  defp target_bot(target, bots), do: Enum.find(bots, &(&1.id == target.bot_id))

  defp testable?(target, bots) do
    bot = target_bot(target, bots)
    target.enabled and not is_nil(bot) and bot.enabled
  end

  defp test_description(target, bots, assigns) do
    bot = target_bot(target, bots)

    cond do
      !target.enabled ->
        t(
          assigns,
          "Das Ziel ist deaktiviert. Aktiviere und speichere es, um eine Testnachricht zu senden.",
          "The target is disabled. Enable and save it to send a test message."
        )

      is_nil(bot) or !bot.enabled ->
        t(
          assigns,
          "Der Bot dieses Ziels ist deaktiviert. Aktiviere ihn, um eine Testnachricht zu senden.",
          "This target's bot is disabled. Enable it to send a test message."
        )

      true ->
        t(
          assigns,
          "Sendet eine kurze Nachricht in diesen Chat. So prüfst du Bot, Chat-ID und Berechtigungen, ohne auf eine neue Bewertung zu warten.",
          "Sends a short message to this chat. This checks bot, chat ID and permissions without waiting for a new review."
        )
    end
  end

  @impl true
  def render(%{bot: %{}} = assigns) do
    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={@bot.name}
      description={bot_meta(@bot, assigns)}
      back={back(assigns)}
    >
      <:actions><.bot_status bot={@bot} locale={@locale} /></:actions>

      <form id={"bot-form-#{@bot.id}"} phx-submit="update_bot" class="admForm admStack">
        <input type="hidden" name="botId" value={@bot.id} />
        <.adm_section id="bot-general" title="Bot">
          <details
            :if={@bot.last_error}
            id={"bot-#{@bot.id}-error"}
            class="admTech"
            phx-mounted={JS.ignore_attributes("open")}
          >
            <summary>{t(assigns, "Technische Fehlerdetails", "Technical error details")}</summary>
            <pre>{@bot.last_error}</pre>
          </details>
          <div class="admGrid2">
            <.field
              label={t(assigns, "Name", "Name")}
              error={t(assigns, "Bitte einen Namen eingeben.", "Please enter a name.")}
            >
              <input name="name" required maxlength="100" value={@bot.name} autocomplete="off" />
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
            checked={@bot.enabled}
          />
          <ReviewRelayWeb.SecurityComponents.step_up_fields
            actor={@current_actor}
            locale={@locale}
            active={@step_up_active}
          />
        </.adm_section>

        <div class="admSaveBar">
          <button class="button" type="submit">{t(assigns, "Speichern", "Save")}</button>
        </div>
      </form>

      <.adm_section
        id="bot-delete-section"
        tone="danger"
        title={t(assigns, "Bot löschen", "Delete bot")}
        description={
          cond do
            @delivered > 0 ->
              t(
                assigns,
                "Hat bereits #{@delivered} Review(s) zugestellt und kann deshalb nicht gelöscht werden. Deaktiviere den Bot stattdessen – der Zustellverlauf bleibt erhalten.",
                "Has already delivered #{@delivered} review(s), so it cannot be deleted. Disable the bot instead – the delivery history is kept."
              )

            @bot_targets > 0 ->
              t(
                assigns,
                "Löscht den Bot und seine #{@bot_targets} Ziel(e) endgültig.",
                "Permanently deletes the bot and its #{@bot_targets} target(s)."
              )

            true ->
              t(
                assigns,
                "Löscht den Bot und seinen gespeicherten Token endgültig.",
                "Permanently deletes the bot and its stored token."
              )
          end
        }
      >
        <:footer :if={@delivered == 0}>
          <form id={"bot-delete-#{@bot.id}"} phx-submit="delete_bot">
            <input type="hidden" name="botId" value={@bot.id} />
            <button
              type="submit"
              class="button danger"
              data-confirm={
                t(
                  assigns,
                  "Telegram-Bot „#{@bot.name}“#{if @bot_targets > 0, do: " und seine #{@bot_targets} Ziel(e)", else: ""} endgültig löschen?",
                  "Permanently delete the Telegram bot “#{@bot.name}”#{if @bot_targets > 0, do: " and its #{@bot_targets} target(s)", else: ""}?"
                )
              }
            >
              {t(assigns, "Löschen", "Delete")}
            </button>
          </form>
        </:footer>
      </.adm_section>
    </Layouts.settings>
    """
  end

  def render(%{target: %{}} = assigns) do
    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={@target.name}
      description={"#{bot_name(@target, assigns)} · Chat #{@target.chat_id} · #{allowed_users(@target, assigns)}"}
      back={back(assigns)}
    >
      <:actions :if={@target.is_default or !@target.enabled}>
        <.target_status target={@target} locale={@locale} />
      </:actions>

      <form id={"target-form-#{@target.id}"} phx-submit="update_target" class="admForm admStack">
        <input type="hidden" name="targetId" value={@target.id} />
        <.adm_section id="target-chat" title="Chat">
          <div class="admGrid2">
            <.field label="Bot">
              <select name="botId" required>
                <option :for={bot <- @bots} value={bot.id} selected={bot.id == @target.bot_id}>
                  {@bot_names[bot.id]}
                </option>
              </select>
            </.field>
            <.field
              label={t(assigns, "Name", "Name")}
              error={t(assigns, "Bitte einen Namen eingeben.", "Please enter a name.")}
            >
              <input name="name" required maxlength="100" value={@target.name} autocomplete="off" />
            </.field>
            <.field
              label={t(assigns, "Chat- oder Gruppen-ID", "Chat or group ID")}
              error={t(assigns, "Nur Ziffern, ggf. mit führendem Minus.", "Digits only, optionally with a leading minus.")}
            >
              <input
                name="chatId"
                required
                pattern="-?[0-9]+"
                inputmode="numeric"
                value={@target.chat_id}
                autocomplete="off"
                class="admMono"
              />
            </.field>
            <.field
              label={t(assigns, "Berechtigte Telegram-User-IDs", "Allowed Telegram user IDs")}
              optional={t(assigns, "optional", "optional")}
              hint={t(assigns, "Kommagetrennt. Leer = alle im Chat.", "Comma-separated. Blank = everyone in the chat.")}
            >
              <input
                name="allowedUserIds"
                value={@target.allowed_user_ids || ""}
                placeholder="123456789, 987654321"
                autocomplete="off"
                class="admMono"
              />
            </.field>
          </div>
        </.adm_section>

        <.adm_section id="target-delivery" title={t(assigns, "Zustellung", "Delivery")}>
          <div class="admCheckGroup">
            <.check_field
              name="isDefault"
              label={t(assigns, "Als Standardziel verwenden", "Use as default target")}
              description={t(assigns, "Apps ohne eigenes Ziel senden hierhin.", "Apps without their own target send here.")}
              checked={@target.is_default}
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
              checked={@target.enabled}
            />
          </div>
          <ReviewRelayWeb.SecurityComponents.step_up_fields
            actor={@current_actor}
            locale={@locale}
            active={@step_up_active}
          />
        </.adm_section>

        <div class="admSaveBar">
          <button class="button" type="submit">{t(assigns, "Speichern", "Save")}</button>
        </div>
      </form>

      <.adm_section
        id="target-test"
        title={t(assigns, "Testnachricht", "Test message")}
        description={test_description(@target, @bots, assigns)}
      >
        <:footer>
          <form id={"target-test-#{@target.id}"} phx-submit="send_test">
            <input type="hidden" name="targetId" value={@target.id} />
            <button
              type="submit"
              class="button secondary"
              disabled={!testable?(@target, @bots)}
              phx-disable-with={t(assigns, "Wird gesendet …", "Sending …")}
            >
              {t(assigns, "Testnachricht senden", "Send test message")}
            </button>
          </form>
        </:footer>
      </.adm_section>

      <.adm_section
        id="target-delete-section"
        tone="danger"
        title={t(assigns, "Ziel löschen", "Delete target")}
        description={
          cond do
            @delivered > 0 ->
              t(
                assigns,
                "Hat bereits #{@delivered} Review(s) erhalten und kann deshalb nicht gelöscht werden. Deaktiviere das Ziel stattdessen – der Zustellverlauf bleibt erhalten.",
                "Has already received #{@delivered} review(s), so it cannot be deleted. Disable the target instead – the delivery history is kept."
              )

            @assigned > 0 ->
              t(
                assigns,
                "#{@assigned} App(s) verwenden dieses Ziel und nutzen danach das Standardziel.",
                "#{@assigned} app(s) use this target and will fall back to the default target."
              )

            true ->
              t(assigns, "Entfernt das Ziel endgültig.", "Permanently removes the target.")
          end
        }
      >
        <:footer :if={@delivered == 0}>
          <form id={"target-delete-#{@target.id}"} phx-submit="delete_target">
            <input type="hidden" name="targetId" value={@target.id} />
            <button
              type="submit"
              class="button danger"
              data-confirm={
                t(
                  assigns,
                  "Telegram-Ziel „#{@target.name}“ endgültig löschen?",
                  "Permanently delete the Telegram target “#{@target.name}”?"
                )
              }
            >
              {t(assigns, "Löschen", "Delete")}
            </button>
          </form>
        </:footer>
      </.adm_section>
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
      title="Telegram"
      description={
        t(
          assigns,
          "Bots und Ziel-Chats für Review-Benachrichtigungen und Freigaben direkt in Telegram.",
          "Bots and target chats for review notifications and approvals right inside Telegram."
        )
      }
    >
      <details id="telegram-help" class="helpDisclosure" phx-mounted={JS.ignore_attributes("open")}>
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
          <.link_row :for={bot <- @bots} id={"bot-#{bot.id}"} navigate={~p"/telegram/bots/#{bot.id}"}>
            <:title>{bot.name}</:title>
            <:meta>{bot_meta(bot, assigns)}</:meta>
            <:status><.bot_status bot={bot} locale={@locale} /></:status>
          </.link_row>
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
          <.link_row :for={target <- @targets} id={"target-#{target.id}"} navigate={~p"/telegram/targets/#{target.id}"}>
            <:title>{target.name}</:title>
            <:meta>
              {bot_name(target, assigns)} · Chat <span class="admMono">{target.chat_id}</span>
              · {allowed_users(target, assigns)}
            </:meta>
            <:status><.target_status target={target} locale={@locale} /></:status>
          </.link_row>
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
