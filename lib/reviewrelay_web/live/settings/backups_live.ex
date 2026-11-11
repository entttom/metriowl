defmodule ReviewRelayWeb.SettingsLive.Backups do
  @moduledoc """
  Backups page (port of `src/app/settings/backups/page.tsx` plus the `backup_save`, `backup_run`, `backup_test`
  actions of `/api/operations` and `restore_drill` of `/api/platform`): encrypted download (BackupButton hook →
  `ReviewRelayWeb.BackupController`), external WebDAV/S3 target with inline step-up, restore drills.

  `/settings/backups` offers the download and leads to the two areas, each on its own page with a back link:
  `/settings/backups/external` (target settings) and `/settings/backups/restore-check` (restore drills).
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.SettingsComponents
  alias ReviewRelay.Settings.{ExternalBackup, RestoreDrills}
  alias ReviewRelayWeb.{Feedback, SettingsLabels}
  alias ReviewRelayWeb.SettingsLive.Helpers

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(client_ip: Helpers.client_ip(socket))
     |> load()}
  end

  @impl true
  def handle_params(_params, _uri, socket),
    do: {:noreply, assign(socket, page_title: title(socket.assigns.live_action))}

  defp title(:external), do: dgettext("settings", "External backups")
  defp title(:restore_check), do: dgettext("settings", "Restore check")
  defp title(_), do: dgettext("settings", "Backups")

  defp load(socket) do
    actor = socket.assigns.current_actor
    drills = RestoreDrills.list(actor.tenant_id, 20)

    assign(socket,
      backup: ExternalBackup.get(actor.tenant_id),
      drills: drills,
      last_drill: List.first(drills),
      step_up_active: Helpers.step_up_active?(actor),
      summary: ReviewRelay.Onboarding.summary(actor.tenant_id, actor.user_id)
    )
  end

  @impl true
  def handle_event("backup_save", params, socket) do
    actor = socket.assigns.current_actor

    input = %{
      enabled: Helpers.checked?(params, "enabled"),
      provider: params["provider"],
      endpoint: params["endpoint"],
      bucket: params["bucket"],
      region: params["region"],
      prefix: params["prefix"],
      username: params["username"],
      password: params["password"],
      access_key: params["accessKey"],
      secret_key: params["secretKey"],
      backup_passphrase: params["backupPassphrase"]
    }

    with :ok <- Helpers.require_step_up(actor, params, socket.assigns.client_ip),
         {:ok, _} <- ExternalBackup.save(actor.tenant_id, actor, input) do
      {:noreply,
       socket
       |> Feedback.put_success({"Externe Backup-Einstellungen gespeichert.", "External backup settings saved."})
       |> load()}
    else
      {:error, error} -> {:noreply, socket |> Feedback.put_error(error) |> load()}
    end
  end

  def handle_event("backup_run", _params, socket) do
    case ExternalBackup.run_backup(socket.assigns.current_actor.tenant_id, true) do
      {:ok, %{bytes: bytes}} ->
        {:noreply,
         socket
         |> Feedback.put_success({"Backup erstellt (#{bytes} Bytes).", "Backup created (#{bytes} bytes)."})
         |> load()}

      {:ok, %{skipped: true}} ->
        {:noreply,
         socket
         |> Feedback.put_error_text(
           {"Es wurde kein Backup erstellt: Externe Backups sind deaktiviert.",
            "No backup was created: external backups are disabled."}
         )
         |> load()}

      {:error, error} ->
        {:noreply, socket |> Feedback.put_error(error) |> load()}
    end
  end

  def handle_event("backup_test", _params, socket) do
    case ExternalBackup.run_restore_test(socket.assigns.current_actor.tenant_id) do
      {:ok, %{skipped: true}} ->
        {:noreply,
         socket |> Feedback.put_success({"Wiederherstellungstest übersprungen.", "Restore test skipped."}) |> load()}

      {:ok, %{backup_name: name}} ->
        {:noreply,
         socket
         |> Feedback.put_success({"Wiederherstellungstest erfolgreich: #{name}.", "Restore test successful: #{name}."})
         |> load()}

      {:error, error} ->
        {:noreply, socket |> Feedback.put_error(error) |> load()}
    end
  end

  def handle_event("restore_drill", _params, socket) do
    actor = socket.assigns.current_actor
    label = "manual by #{actor.user && actor.user.username}"

    case RestoreDrills.run(actor.tenant_id, label) do
      %{status: "passed"} = result ->
        {:noreply,
         socket
         |> Feedback.put_success(
           {"Wiederherstellungsprüfung bestanden · Schema v#{result.schema_version} · #{result.quick_check}",
            "Restore drill passed · schema v#{result.schema_version} · #{result.quick_check}"}
         )
         |> load()}

      result ->
        {:noreply,
         socket
         |> put_flash(:error, %{
           message:
             ReviewRelayWeb.I18n.tr(
               socket.assigns.locale,
               "Wiederherstellungsprüfung fehlgeschlagen.",
               "Restore drill failed."
             ),
           detail: result.error
         })
         |> load()}
    end
  end

  attr :backup, :any, required: true
  attr :locale, :string, required: true

  defp external_pill(assigns) do
    ~H"""
    <%= cond do %>
      <% is_nil(@backup) -> %>
        <.status_pill>{dgettext("settings", "Not configured")}</.status_pill>
      <% !@backup.enabled -> %>
        <.status_pill tone="warn">{dgettext("settings", "Disabled")}</.status_pill>
      <% @backup.last_error -> %>
        <.status_pill tone="bad">{dgettext("settings", "Error")}</.status_pill>
      <% @backup.last_backup_at -> %>
        <.status_pill tone="good">
          {dgettext("settings", "Last %{when}", when: ReviewRelayWeb.Format.relative(@backup.last_backup_at, @locale))}
        </.status_pill>
      <% true -> %>
        <.status_pill tone="good">{dgettext("settings", "Active")}</.status_pill>
    <% end %>
    """
  end

  attr :last_drill, :any, required: true

  defp drill_pill(assigns) do
    ~H"""
    <.status_pill :if={@last_drill} tone={SettingsLabels.drill_tone(@last_drill.status)}>
      {SettingsLabels.drill_label(@last_drill.status)}
    </.status_pill>
    <.status_pill :if={!@last_drill}>{dgettext("settings", "Never checked")}</.status_pill>
    """
  end

  # One-line summaries of the overview rows.
  defp external_meta(nil, _locale), do: dgettext("settings", "No external backup target yet")

  defp external_meta(backup, locale) do
    target = if backup.provider == "s3", do: "S3", else: "WebDAV"

    last =
      if backup.last_backup_at,
        do: "#{dgettext("settings", "Last backup")} #{ReviewRelayWeb.Format.date_time(backup.last_backup_at, locale)}",
        else: dgettext("settings", "No backup yet")

    "#{dgettext("settings", "Target: %{target}", target: target)} · #{last}"
  end

  defp drill_meta(nil, _locale), do: dgettext("settings", "No check has been run yet")

  defp drill_meta(drill, locale),
    do: dgettext("settings", "Last check %{when}", when: ReviewRelayWeb.Format.date_time(drill.checked_at, locale))

  defp overview_back, do: %{href: ~p"/settings/backups", label: dgettext("settings", "Backups")}

  @impl true
  def render(%{live_action: :external} = assigns) do
    assigns =
      assign(assigns, keep_hint: assigns.backup && dgettext("settings", "Leave blank to keep the stored value."))

    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={dgettext("settings", "External backups")}
      description={
        dgettext(
          "settings",
          "Backs up ReviewRelay encrypted to WebDAV or S3-compatible storage. Keep the backup passphrase outside ReviewRelay."
        )
      }
      back={overview_back()}
    >
      <:actions><.external_pill backup={@backup} locale={@locale} /></:actions>

      <.adm_section :if={@backup} id="external" title={dgettext("settings", "Status")}>
        <:action :if={@backup.enabled}>
          <button class="button secondary sm" type="button" phx-click="backup_run" phx-disable-with="…">
            {dgettext("settings", "Run backup now")}
          </button>
          <button class="button ghost sm" type="button" phx-click="backup_test" phx-disable-with="…">
            {dgettext("settings", "Test restore")}
          </button>
        </:action>
        <.fact_list items={[
          {dgettext("settings", "Last backup"), ReviewRelayWeb.Format.date_time(@backup.last_backup_at, @locale)},
          {dgettext("settings", "Last restore test"),
           ReviewRelayWeb.Format.date_time(@backup.last_restore_test_at, @locale)}
        ]} />
        <details :if={@backup.last_error} id="backup-error" class="admTech" phx-mounted={JS.ignore_attributes("open")}>
          <summary>{dgettext("settings", "Show last error")}</summary>
          <pre>{@backup.last_error}</pre>
        </details>
      </.adm_section>

      <.adm_section
        id="external-target"
        title={if @backup, do: dgettext("settings", "Edit target"), else: dgettext("settings", "Set up target")}
        description={
          if !@backup,
            do:
              dgettext(
                "settings",
                "Without an external target, backups only exist when you download them manually."
              )
        }
      >
        <form id="backup-settings" phx-submit="backup_save" class="admForm admBackupForm">
          <.check_field
            name="enabled"
            label={dgettext("settings", "Enable external backups")}
            checked={(@backup && @backup.enabled) == true}
          />
          <div class="admGrid2">
            <.field label={dgettext("settings", "Provider")}>
              <select name="provider">
                <option value="webdav" selected={(@backup && @backup.provider) != "s3"}>WebDAV</option>
                <option value="s3" selected={(@backup && @backup.provider) == "s3"}>
                  {dgettext("settings", "S3 / S3-compatible")}
                </option>
              </select>
            </.field>
            <.field
              label={dgettext("settings", "Endpoint")}
              error={dgettext("settings", "Please enter a full https URL.")}
            >
              <input
                name="endpoint"
                type="url"
                value={@backup && @backup.endpoint}
                autocomplete="off"
                spellcheck="false"
              />
            </.field>
          </div>
          <div class="admGrid3 admS3Only">
            <.field label="Bucket">
              <input name="bucket" value={@backup && @backup.bucket} autocomplete="off" spellcheck="false" />
            </.field>
            <.field label={dgettext("settings", "Region")}>
              <input name="region" value={@backup && @backup.region} autocomplete="off" spellcheck="false" />
            </.field>
            <.field label={dgettext("settings", "Prefix")}>
              <input
                name="prefix"
                value={(@backup && @backup.prefix) || "reviewrelay"}
                autocomplete="off"
                spellcheck="false"
              />
            </.field>
          </div>
          <div class="admGrid2 admWebdavOnly">
            <.field label={dgettext("settings", "WebDAV username")} hint={@keep_hint}>
              <input name="username" autocomplete="off" />
            </.field>
            <.field label={dgettext("settings", "WebDAV password")} hint={@keep_hint}>
              <input type="password" name="password" autocomplete="new-password" />
            </.field>
          </div>
          <div class="admGrid2 admS3Only">
            <.field label={dgettext("settings", "S3 access key")} hint={@keep_hint}>
              <input name="accessKey" autocomplete="off" spellcheck="false" />
            </.field>
            <.field label={dgettext("settings", "S3 secret key")} hint={@keep_hint}>
              <input type="password" name="secretKey" autocomplete="new-password" />
            </.field>
          </div>
          <.field
            label={dgettext("settings", "Backup passphrase")}
            hint={@keep_hint || dgettext("settings", "Encrypts every backup. Without it a backup cannot be restored.")}
          >
            <input type="password" name="backupPassphrase" autocomplete="new-password" />
          </.field>
          <.step_up_fieldset
            active={@step_up_active}
            hint={
              dgettext(
                "settings",
                "The backup target receives a full copy of the database. Then valid for 10 minutes in this session."
              )
            }
          />
          <div class="admRowActions">
            <button class="button" type="submit">{dgettext("settings", "Save backup settings")}</button>
          </div>
        </form>
      </.adm_section>
    </Layouts.settings>
    """
  end

  def render(%{live_action: :restore_check} = assigns) do
    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={dgettext("settings", "Restore check")}
      description={dgettext("settings", "Verifies that a backup can be restored and read successfully.")}
      back={overview_back()}
    >
      <:actions><.drill_pill last_drill={@last_drill} /></:actions>

      <.adm_section id="restore-check" flush title={dgettext("settings", "Recent checks")}>
        <:action>
          <button class="button secondary sm" type="button" phx-click="restore_drill" phx-disable-with="…">
            {dgettext("settings", "Check now")}
          </button>
        </:action>
        <div :if={@drills != []} class="admTableWrap admStackTable">
          <table>
            <thead>
              <tr>
                <th>{dgettext("settings", "Time")}</th>
                <th>{dgettext("settings", "Status")}</th>
                <th>{dgettext("settings", "Schema")}</th>
                <th>{dgettext("settings", "Result")}</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={d <- @drills} id={"drill-#{d.id}"}>
                <td data-label={dgettext("settings", "Time")}>
                  {ReviewRelayWeb.Format.date_time(d.checked_at, @locale)}
                </td>
                <td data-label={dgettext("settings", "Status")}>
                  <.status_pill tone={SettingsLabels.drill_tone(d.status)}>
                    {SettingsLabels.drill_label(d.status)}
                  </.status_pill>
                </td>
                <td data-label={dgettext("settings", "Schema")}>
                  {if d.schema_version, do: "v#{d.schema_version}", else: "—"}
                </td>
                <td data-label={dgettext("settings", "Result")}>
                  <small>
                    {if d.status == "failed",
                      do: d.error || dgettext("settings", "Failed"),
                      else: d.quick_check || "OK"}
                  </small>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
        <.empty_state :if={@drills == []} title={dgettext("settings", "No check has been run yet")}>
          {dgettext("settings", "The check works on a temporary copy and leaves the live data untouched.")}
        </.empty_state>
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
      title={dgettext("settings", "Backups")}
      description={
        dgettext(
          "settings",
          "Download a backup, set up automatic external backups and check that a backup can be restored."
        )
      }
    >
      <.adm_section
        id="download"
        title={dgettext("settings", "Download backup")}
        description={
          dgettext(
            "settings",
            "A complete, encrypted copy of this workspace's data. Contains encrypted credentials – store it safely."
          )
        }
      >
        <.backup_button
          primary
          step_up={!@step_up_active}
          username={@current_user && (@current_user.email || @current_user.username)}
        />
      </.adm_section>

      <.adm_section
        flush
        id="backup-areas"
        title={dgettext("settings", "Automatic protection")}
        description={dgettext("settings", "Open an area to configure it.")}
      >
        <div class="admList">
          <.link_row id="backups-external-row" navigate={~p"/settings/backups/external"}>
            <:title>{dgettext("settings", "External backups")}</:title>
            <:meta>{external_meta(@backup, @locale)}</:meta>
            <:status><.external_pill backup={@backup} locale={@locale} /></:status>
          </.link_row>
          <.link_row id="backups-restore-check-row" navigate={~p"/settings/backups/restore-check"}>
            <:title>{dgettext("settings", "Restore check")}</:title>
            <:meta>{drill_meta(@last_drill, @locale)}</:meta>
            <:status><.drill_pill last_drill={@last_drill} /></:status>
          </.link_row>
        </div>
      </.adm_section>
    </Layouts.settings>
    """
  end
end
