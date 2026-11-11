defmodule ReviewRelayWeb.SettingsLive.Debug do
  @moduledoc """
  Diagnostics & tests (port of `src/app/debug/page.tsx`, `src/app/api/debug/*` and `TranscriptionDebugForm.tsx`):
  configuration warnings, database status, and test buttons that call the public functions of the owning areas
  (`ReviewRelay.Settings.Contracts`): Telegram, OpenAI (+ transcription upload, 25 MB), App Store Connect, test email,
  review poll, release-notes sync and insights recalculation.
  """
  use ReviewRelayWeb, :live_view

  alias ReviewRelay.Notifications.{SmtpSetting, TelegramBot, TelegramTarget}
  alias ReviewRelay.Reviews.AppStoreConnection
  alias ReviewRelay.Settings.{ConfigStatus, Contracts, DbStatus}
  alias ReviewRelayWeb.Feedback
  alias ReviewRelayWeb.SettingsLive.Helpers

  @max_audio 25 * 1024 * 1024

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: dgettext("settings", "Diagnostics & tests"), transcription: nil, transcription_error: nil)
     |> allow_upload(:audio,
       accept: ~w(audio/* .mp3 .mp4 .mpeg .wav .webm),
       max_entries: 1,
       max_file_size: @max_audio
     )
     |> load()}
  end

  defp load(socket) do
    actor = socket.assigns.current_actor
    tenant_id = actor.tenant_id
    opts = ReviewRelay.Tenancy.opts(actor)
    bots = TelegramBot |> Ash.read!(opts) |> Map.new(&{&1.id, if(&1.username, do: "@#{&1.username}", else: &1.name)})

    assign(socket,
      warnings: ConfigStatus.warnings(tenant_id, socket.assigns.locale),
      connections: AppStoreConnection |> Ash.Query.sort(created_at: :asc) |> Ash.read!(opts),
      targets: TelegramTarget |> Ash.Query.sort(name: :asc) |> Ash.read!(opts),
      bot_names: bots,
      openai:
        if(ReviewRelay.AI.OpenAI.configured?(tenant_id),
          do: %{model: ReviewRelay.AI.OpenAI.default_model(tenant_id)}
        ),
      smtp: SmtpSetting |> Ash.Query.limit(1) |> Ash.read_one!(opts),
      database: DbStatus.report(tenant_id),
      poll_interval: ReviewRelay.RuntimeConfig.poll_interval_seconds(),
      summary: ReviewRelay.Onboarding.summary(tenant_id, actor.user_id)
    )
  end

  defp audit(socket, event, opts) do
    actor = socket.assigns.current_actor
    ReviewRelay.Audit.log(actor.tenant_id, event, Keyword.put(opts, :actor, actor))
  end

  @impl true
  def handle_event("telegram_test", params, socket) do
    target_id = String.trim(to_string(params["targetId"] || ""))
    tenant_id = socket.assigns.current_actor.tenant_id

    cond do
      target_id == "" ->
        {:noreply,
         Feedback.put_error_text(socket, {"Bitte ein Telegram-Ziel auswählen.", "Please select a Telegram target."})}

      not Enum.any?(socket.assigns.targets, &(&1.id == target_id and &1.enabled)) ->
        {:noreply,
         Feedback.put_error_text(
           socket,
           {"Das ausgewählte Telegram-Ziel wurde nicht gefunden oder ist deaktiviert.",
            "The selected Telegram target was not found or is disabled."}
         )}

      true ->
        case Contracts.call(:telegram_test, [tenant_id, target_id]) do
          {:error, error} ->
            {:noreply, Feedback.put_error(socket, error, :telegram)}

          _ ->
            audit(socket, "debug.telegram_test_sent", entity_type: "telegram_target", entity_id: target_id)

            {:noreply,
             Feedback.put_success(
               socket,
               {"Telegram-Testnachricht wurde gesendet.", "Telegram test message was sent."},
               {"Teste in Telegram den Rückweg oder den vollständigen AI-Demo-Flow.",
                "In Telegram, test the return path or the full AI demo flow."}
             )}
        end
    end
  end

  def handle_event("openai_test", _params, socket) do
    case Contracts.call(:openai_test, [socket.assigns.current_actor.tenant_id]) do
      {:ok, %{model: model, text: text}} ->
        audit(socket, "debug.openai_test_completed", entity_type: "openai", detail: %{model: model})
        snippet = String.slice(to_string(text), 0, 240)

        {:noreply,
         Feedback.put_success(
           socket,
           {"OpenAI-Test erfolgreich.", "OpenAI test successful."},
           {"Modell: #{model} · Antwort: #{snippet}", "Model: #{model} · Response: #{snippet}"}
         )}

      {:error, error} ->
        {:noreply, Feedback.put_error(socket, error, :openai)}
    end
  end

  def handle_event("appstore_test", params, socket) do
    connection_id = String.trim(to_string(params["connectionId"] || ""))

    if connection_id == "" do
      {:noreply,
       Feedback.put_error_text(
         socket,
         {"Bitte eine App-Store-Connect-Verbindung auswählen.", "Please select an App Store Connect connection."}
       )}
    else
      case Contracts.call(:appstore_test, [socket.assigns.current_actor.tenant_id, connection_id]) do
        {:ok, result} ->
          audit(socket, "debug.appstore_test_completed", entity_type: "app_store_connection", entity_id: connection_id)
          name = is_map(result) && result[:name]

          detail =
            if name,
              do: {"Lesetest erfolgreich: #{name}", "Read test successful: #{name}"},
              else: {"Lesetest erfolgreich.", "Read test successful."}

          {:noreply,
           Feedback.put_success(
             socket,
             {"App Store Connect ist erreichbar und der API-Key wurde akzeptiert.",
              "App Store Connect is reachable and the API key was accepted."},
             detail
           )}

        {:error, error} ->
          {:noreply, Feedback.put_error(socket, error, :appstore)}
      end
    end
  end

  # Same route as the delivery page (`/api/notifications/test-email`): same checks, audit and messages.
  def handle_event("test_email", params, socket) do
    actor = socket.assigns.current_actor
    to = String.trim(to_string(params["to"] || ""))

    case Contracts.call(:test_email, [actor.tenant_id, actor, to]) do
      {:ok, message, detail} ->
        {:noreply, Feedback.put_success(socket, pair(message), pair(detail))}

      {:error, %ReviewRelay.UserError{} = message, detail} ->
        {:noreply, Feedback.put_error_text(socket, pair(message), pair(detail))}

      {:error, error, _detail} ->
        {:noreply, Feedback.put_error(socket, error, :smtp)}

      {:error, error} ->
        {:noreply, Feedback.put_error(socket, error, :smtp)}
    end
  end

  def handle_event("poll_now", _params, socket) do
    case Contracts.poll(socket.assigns.current_actor.tenant_id) do
      {:error, error} ->
        {:noreply, Feedback.put_error(socket, error, :appstore)}

      _ ->
        audit(socket, "debug.review_poll_completed", entity_type: "reviews")

        {:noreply,
         socket
         |> Feedback.put_success(
           {"Review-Poll abgeschlossen.", "Review poll completed."},
           {"App Store Connect wurde wie im Worker abgefragt. Neue Reviews wurden nach den normalen Regeln verarbeitet.",
            "App Store Connect was queried just like in the worker. New reviews were processed according to the normal rules."}
         )
         |> load()}
    end
  end

  def handle_event("release_sync", _params, socket) do
    case Contracts.release_sync(socket.assigns.current_actor.tenant_id) do
      {:error, error} ->
        {:noreply, Feedback.put_error(socket, error)}

      {:ok, result} ->
        apple = result[:app_store] || 0
        google = result[:google_play] || 0
        failed = result[:failed] || 0

        detail =
          if failed > 0,
            do: {"#{failed} Apple-Sync(s) fehlgeschlagen.", "#{failed} Apple sync(s) failed."}

        {:noreply,
         Feedback.put_success(
           socket,
           {"Release Notes synchronisiert: Apple #{apple}, Google #{google}.",
            "Release notes synced: Apple #{apple}, Google #{google}."},
           detail
         )}
    end
  end

  def handle_event("insights_run", _params, socket) do
    _ = Contracts.insights_run(socket.assigns.current_actor.tenant_id)

    {:noreply,
     Feedback.put_success(socket, {"Insights und Reports neu berechnet.", "Insights and reports recalculated."})}
  end

  def handle_event("validate_audio", _params, socket), do: {:noreply, socket}

  def handle_event("transcribe", _params, socket) do
    tenant_id = socket.assigns.current_actor.tenant_id

    # A rejected file (too large, wrong type) never finishes uploading; consuming it would raise. Its error is
    # already shown next to the file field.
    results =
      case uploaded_entries(socket, :audio) do
        {_done, []} ->
          consume_uploaded_entries(socket, :audio, fn %{path: path}, entry ->
            {:ok, {Helpers.read_upload(path), entry}}
          end)

        {_done, _rejected} ->
          :rejected
      end

    case results do
      [{data, entry}] ->
        case Contracts.call(:transcribe, [
               tenant_id,
               %{data: data, filename: entry.client_name, content_type: entry.client_type}
             ]) do
          {:ok, %{text: text, model: model}} ->
            audit(socket, "debug.transcription_test_completed",
              entity_type: "openai",
              detail: %{model: model, bytes: byte_size(data), filename: entry.client_name}
            )

            {:noreply, assign(socket, transcription: "#{model || "OpenAI"}: #{text}", transcription_error: nil)}

          {:error, error} ->
            friendly = Feedback.friendly_error(error, :openai, socket.assigns.locale)
            text = Enum.join(Enum.reject([friendly.message, friendly.detail], &is_nil/1), " ")
            {:noreply, assign(socket, transcription: nil, transcription_error: text)}
        end

      :rejected ->
        {:noreply, assign(socket, transcription: nil, transcription_error: nil)}

      _ ->
        {:noreply,
         assign(socket, transcription: nil, transcription_error: dgettext("settings", "Please select an audio file."))}
    end
  end

  defp pair(nil), do: nil
  defp pair(%ReviewRelay.UserError{de: de, en: en}), do: {de, en}
  defp pair(text) when is_binary(text), do: {text, text}

  defp upload_error(:too_large), do: dgettext("settings", "The audio file is larger than 25 MB.")
  defp upload_error(:not_accepted), do: dgettext("settings", "Please select an audio file.")
  defp upload_error(_), do: dgettext("settings", "Invalid request.")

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
      title={dgettext("settings", "Diagnostics & tests")}
      description={dgettext("settings", "Test individual integrations without publishing a real response.")}
    >
      <div class="notice info">
        <strong>{dgettext("settings", "Safe test mode")}</strong>
        <p>
          {dgettext(
            "settings",
            "Telegram, OpenAI and email tests do not create real reviews and never publish anything. Only “Run review poll” fetches real reviews."
          )}
        </p>
      </div>

      <.adm_section id="config" title={dgettext("settings", "Configuration")}>
        <:status>
          <.status_pill :if={@warnings != []} tone="warn">
            {dngettext("settings", "1 issue", "%{count} issues", length(@warnings))}
          </.status_pill>
          <.status_pill :if={@warnings == []} tone="good">OK</.status_pill>
        </:status>
        <div :if={@warnings != []} class="admCheckGroup">
          <div :for={w <- @warnings} class="notice warn">
            <strong>{w.title}</strong><p>{w.detail}</p>
          </div>
        </div>
        <p :if={@warnings == []} class="fieldHint">{dgettext("settings", "No obvious configuration problems detected.")}</p>
        <.fact_list items={[
          {dgettext("settings", "Polling interval"),
           dgettext("settings", "%{seconds} seconds (server-wide)", seconds: @poll_interval)}
        ]} />
      </.adm_section>

      <form id="debug-telegram" phx-submit="telegram_test">
        <.adm_section
          id="telegram"
          title="Telegram"
          description={
            dgettext(
              "settings",
              "Sends a demo review to a target. Its test button also verifies the return path through Telegram."
            )
          }
        >
          <.field :if={@targets != []} label={dgettext("settings", "Telegram target")}>
            <select name="targetId" required>
              <option value="" disabled selected={length(@targets) != 1}>{dgettext("settings", "Select target")}</option>
              <option :for={t <- @targets} value={t.id} selected={length(@targets) == 1}>
                {t.name} — {@bot_names[t.bot_id] || dgettext("settings", "Unknown bot")}
              </option>
            </select>
          </.field>
          <.not_configured
            :if={@targets == []}
            text={dgettext("settings", "No Telegram target configured yet.")}
            href="/telegram"
            label={dgettext("settings", "Set up Telegram")}
          />
          <:footer>
            <button class="button secondary" type="submit" disabled={@targets == []} phx-disable-with="…">
              {dgettext("settings", "Send test review")}
            </button>
          </:footer>
        </.adm_section>
      </form>

      <form id="debug-openai" phx-submit="openai_test">
        <.adm_section
          id="openai"
          title="OpenAI"
          description={
            dgettext(
              "settings",
              "Runs a small real API request with the configured model to verify the key, model access and network."
            )
          }
        >
          <.fact_list :if={@openai} items={[{dgettext("settings", "Model"), @openai.model}]} />
          <.not_configured
            :if={!@openai}
            text={dgettext("settings", "OpenAI is not configured yet.")}
            href="/openai/access"
            label={dgettext("settings", "Set up OpenAI")}
          />
          <:footer>
            <button class="button secondary" type="submit" disabled={!@openai} phx-disable-with="…">
              {dgettext("settings", "Run OpenAI test")}
            </button>
          </:footer>
        </.adm_section>
      </form>

      <.adm_section
        id="transcription"
        title={dgettext("settings", "OpenAI transcription")}
        description={dgettext("settings", "Upload a short audio file; the recognized text is shown right here.")}
      >
        <form class="stack" id="debug-transcription" phx-submit="transcribe" phx-change="validate_audio">
          <label>
            {dgettext("settings", "Audio file")}
            <.live_file_input upload={@uploads.audio} required />
            <small>{dgettext("settings", "Maximum 25 MB for this debug test. The file is not stored.")}</small>
          </label>
          <p :for={entry <- @uploads.audio.entries} :if={upload_errors(@uploads.audio, entry) != []} class="fieldError">
            {Enum.map_join(upload_errors(@uploads.audio, entry), " ", &upload_error/1)}
          </p>
          <button
            class="button secondary"
            type="submit"
            disabled={!@openai}
            phx-disable-with={dgettext("settings", "Transcribing …")}
          >
            {dgettext("settings", "Test transcription")}
          </button>
          <div :if={@transcription} class="notice good" role="status">
            <strong>{dgettext("settings", "Transcription successful")}</strong><br />
            <span class="reviewBody">{@transcription}</span>
          </div>
          <div :if={@transcription_error} class="notice bad" role="alert">
            <strong>{dgettext("settings", "Transcription failed")}</strong>
            <p>{@transcription_error}</p>
          </div>
        </form>
      </.adm_section>

      <form id="debug-appstore" phx-submit="appstore_test">
        <.adm_section
          id="appstore"
          title="App Store Connect"
          description={dgettext("settings", "Checks an API key with a read-only request. Nothing is changed at Apple.")}
        >
          <.field :if={@connections != []} label={dgettext("settings", "Connection")}>
            <select name="connectionId" required>
              <option value="" disabled selected={length(@connections) != 1}>
                {dgettext("settings", "Select connection")}
              </option>
              <option :for={c <- @connections} value={c.id} selected={length(@connections) == 1}>
                {c.name} — {c.key_id}
              </option>
            </select>
          </.field>
          <.not_configured
            :if={@connections == []}
            text={dgettext("settings", "No connection configured yet.")}
            href="/connections"
            label={dgettext("settings", "Set up App Store Connect")}
          />
          <:footer>
            <button class="button secondary" type="submit" disabled={@connections == []} phx-disable-with="…">
              {dgettext("settings", "Test connection")}
            </button>
          </:footer>
        </.adm_section>
      </form>

      <form id="debug-email" phx-submit="test_email">
        <.adm_section
          id="email"
          title={dgettext("settings", "Email / SMTP")}
          description={dgettext("settings", "Verifies the SMTP connection and sends a real test email.")}
        >
          <.field
            :if={@smtp && @smtp.enabled}
            label={dgettext("settings", "Recipient")}
            error={dgettext("settings", "Please enter a valid email address.")}
          >
            <input
              type="email"
              name="to"
              required
              value={@current_user && @current_user.email}
              placeholder="name@example.com"
              autocomplete="email"
            />
          </.field>
          <.not_configured
            :if={!(@smtp && @smtp.enabled)}
            text={dgettext("settings", "SMTP is not enabled.")}
            href="/settings/delivery/email"
            label={dgettext("settings", "Set up under Email & push")}
          />
          <:footer>
            <button class="button secondary" type="submit" disabled={!(@smtp && @smtp.enabled)} phx-disable-with="…">
              {dgettext("settings", "Send test email")}
            </button>
          </:footer>
        </.adm_section>
      </form>

      <form id="debug-poll" phx-submit="poll_now">
        <.adm_section
          id="poll"
          title={dgettext("settings", "Review poll")}
          description={
            dgettext(
              "settings",
              "Immediately runs the same poll as the background worker. New real reviews are delivered as in normal operation."
            )
          }
        >
          <:footer>
            <button class="button secondary" type="submit" phx-disable-with="…">{dgettext("settings", "Run review poll")}</button>
          </:footer>
        </.adm_section>
      </form>

      <.adm_section
        id="maintenance"
        title={dgettext("settings", "Maintenance")}
        description={dgettext("settings", "Runs background jobs right away instead of waiting for the next scheduled run.")}
      >
        <div class="admRowActions">
          <button class="button secondary" type="button" phx-click="release_sync" phx-disable-with="…">
            {dgettext("settings", "Sync release notes")}
          </button>
          <button class="button secondary" type="button" phx-click="insights_run" phx-disable-with="…">
            {dgettext("settings", "Recalculate analytics")}
          </button>
        </div>
        <p class="fieldHint">
          {dgettext(
            "settings",
            "Release notes are read from App Store Connect and Google Play; recalculating refreshes insights and reports."
          )}
        </p>
      </.adm_section>

      <.adm_section
        id="database"
        title={dgettext("settings", "Database")}
        description={dgettext("settings", "Integrity check of this workspace's database (runs on every page load).")}
      >
        <:status>
          <.status_pill tone={if @database.ok, do: "good", else: "bad"}>
            {if @database.ok, do: "OK", else: dgettext("settings", "Error")}
          </.status_pill>
        </:status>
        <dl class="kv">
          <div style="display: contents">
            <dt>{dgettext("settings", "Migrations")}</dt>
            <dd>{@database.applied} / {@database.expected} · {@database.tables} {dgettext("settings", "tables")}</dd>
          </div>
          <div style="display: contents">
            <dt>PostgreSQL</dt>
            <dd><span class="admMono">{@database.server_version}</span></dd>
          </div>
        </dl>
        <div :if={@database.pending != []} class="notice bad">
          <strong>{dgettext("settings", "Pending migrations")}</strong>
          <p class="admMono">{Enum.join(@database.pending, ", ")}</p>
        </div>
        <div :if={@database.missing_tables != []} class="notice bad">
          <strong>{dgettext("settings", "Missing tables")}</strong>
          <p class="admMono">{Enum.join(@database.missing_tables, ", ")}</p>
        </div>
        <div :if={@database.missing_triggers != []} class="notice bad">
          <strong>{dgettext("settings", "Missing triggers")}</strong>
          <p class="admMono">{Enum.join(@database.missing_triggers, ", ")}</p>
        </div>
      </.adm_section>
    </Layouts.settings>
    """
  end

  attr :text, :string, required: true
  attr :href, :string, required: true
  attr :label, :string, required: true

  defp not_configured(assigns) do
    ~H"""
    <p class="fieldHint">{@text} <.link navigate={@href}>{@label}</.link></p>
    """
  end
end
