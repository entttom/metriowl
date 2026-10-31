defmodule ReviewRelayWeb.ServerLive.Runtime do
  @moduledoc """
  Server runtime page (port of `src/app/runtime/page.tsx` and `src/app/api/runtime/route.ts`): poll interval
  (`ReviewRelay.RuntimeConfig`, 60–86400 s) and the source of the runtime secrets (never their values).
  """
  use ReviewRelayWeb, :live_view

  alias ReviewRelay.Settings.RuntimeStatus
  alias ReviewRelayWeb.Feedback

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(page_title: dgettext("settings", "Runtime & installation")) |> load()}
  end

  defp load(socket) do
    assign(socket, poll_interval: ReviewRelay.RuntimeConfig.poll_interval_seconds(), secrets: RuntimeStatus.secrets())
  end

  @impl true
  def handle_event("save", params, socket) do
    # Security review finding 4: server changes are confirmed with the password or 2FA code.
    ReviewRelayWeb.StepUpGuard.run(socket, params, &save(params, &1))
  end

  defp save(params, socket) do
    case parse(params["pollIntervalSeconds"]) do
      {:ok, seconds} ->
        {:ok, setting} = ReviewRelay.RuntimeConfig.save_poll_interval(seconds)

        ReviewRelay.ControlAudit.log("runtime.settings_updated",
          server_admin_id: socket.assigns.current_server_admin.id,
          detail: Jason.encode!(%{pollIntervalSeconds: setting.poll_interval_seconds})
        )

        {:noreply,
         socket
         |> Feedback.put_success(
           {"Serverweite Laufzeit-Einstellungen wurden gespeichert.", "Server-wide runtime settings saved."}
         )
         |> load()}

      :error ->
        {:noreply,
         Feedback.put_error_text(
           socket,
           {"Das Polling-Intervall muss zwischen 60 und 86400 Sekunden liegen.",
            "The polling interval must be between 60 and 86400 seconds."}
         )}
    end
  end

  @doc false
  def parse(value) do
    # TS: Number(form.get("pollIntervalSeconds") || 300) – a blank field means the default.
    value = value |> to_string() |> String.trim()
    value = if value == "", do: "300", else: value

    case Float.parse(value) do
      {n, ""} when n >= 60 and n <= 86_400 -> {:ok, round(n)}
      _ -> :error
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.server
      flash={@flash}
      current_actor={@current_actor}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      main_class="admMain"
    >
      <div class="admContent admSingle">
        <.page_header
          class="admPageHeader"
          eyebrow={dgettext("settings", "Server administration")}
          title={dgettext("settings", "Runtime & installation")}
          description={dgettext("settings", "Server-wide settings for all tenants. Visible to server administrators only.")}
        />
        <form id="runtime-form" phx-submit="save">
          <.adm_section
            id="polling"
            title={dgettext("settings", "Review polling")}
            description={
              dgettext(
                "settings",
                "How often the background worker fetches new reviews for each tenant. Changes take effect within 60 seconds, no restart required."
              )
            }
          >
            <.field
              label={dgettext("settings", "Interval in seconds")}
              hint={dgettext("settings", "60 to 86,400 seconds (1 minute to 1 day). Default: 300.")}
              error={dgettext("settings", "Please enter a value between 60 and 86,400.")}
            >
              <input
                type="number"
                inputmode="numeric"
                name="pollIntervalSeconds"
                min="60"
                max="86400"
                step="1"
                value={@poll_interval}
                required
              />
            </.field>
            <ReviewRelayWeb.SecurityComponents.step_up_fields
              actor={@current_actor}
              locale={@locale}
              active={false}
              hint={dgettext("settings", "Server changes are confirmed for every action.")}
            />
            <:footer>
              <span class="admFootNote">
                {dgettext("settings", "Stored in")} <span class="admMono">{RuntimeStatus.runtime_config_location()}</span>
              </span>
              <button class="button" type="submit">{dgettext("settings", "Save")}</button>
            </:footer>
          </.adm_section>
        </form>

        <.adm_section
          id="secrets"
          title={dgettext("settings", "Automatic runtime secrets")}
          description={
            dgettext("settings", "ReviewRelay generates these server-wide keys itself. Their contents are never shown.")
          }
        >
          <dl class="kv">
            <div style="display: contents">
              <dt>Session Secret</dt>
              <dd><.source kind={@secrets.session_source} path={@secrets.session_path} /></dd>
            </div>
            <div style="display: contents">
              <dt>{dgettext("settings", "Encryption key")}</dt>
              <dd><.source kind={@secrets.encryption_source} path={@secrets.encryption_path} /></dd>
            </div>
          </dl>
          <div class="notice warn">
            <strong>{dgettext("settings", "Backup note")}</strong>
            <p>
              {dgettext(
                "settings",
                "Always back up reviewrelay-encryption.key (or keep a server recovery kit) together with the database. Without it, stored credentials cannot be decrypted after a restore."
              )}
            </p>
          </div>
        </.adm_section>

        <.adm_section
          id="env"
          title={dgettext("settings", "Environment variables")}
          description={dgettext("settings", "Normal installations need no secret variables.")}
        >
          <dl class="kv">
            <div style="display: contents">
              <dt><code>REVIEWRELAY_DATA_DIR</code></dt>
              <dd>
                {dgettext(
                  "settings",
                  "Base storage location for keys and generated runtime secrets (default: /data)."
                )}
              </dd>
            </div>
            <div style="display: contents">
              <dt><code>SESSION_SECRET</code></dt>
              <dd>{dgettext("settings", "Optional override when secrets are managed externally.")}</dd>
            </div>
            <div style="display: contents">
              <dt><code>APP_ENCRYPTION_KEY</code></dt>
              <dd>{dgettext("settings", "Optional override when secrets are managed externally.")}</dd>
            </div>
          </dl>
        </.adm_section>
      </div>
    </Layouts.server>
    """
  end

  attr :kind, :string, required: true
  attr :path, :string, default: nil

  defp source(assigns) do
    ~H"""
    <.status_pill :if={@kind == "env"} tone="info">{dgettext("settings", "Set via environment variable")}</.status_pill>
    <span :if={@kind != "env" and @path} class="admMono">{@path}</span>
    <.status_pill :if={@kind != "env" and !@path} tone="warn">{dgettext("settings", "Not found")}</.status_pill>
    """
  end
end
