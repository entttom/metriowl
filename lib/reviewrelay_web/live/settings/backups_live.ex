defmodule ReviewRelayWeb.SettingsLive.Backups do
  @moduledoc """
  Backups page (port of `src/app/settings/backups/page.tsx` plus the `backup_save`, `backup_run`, `backup_test`
  actions of `/api/operations` and `restore_drill` of `/api/platform`): encrypted download (BackupButton hook →
  `ReviewRelayWeb.BackupController`), external WebDAV/S3 target with inline step-up, restore drills.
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
     |> assign(page_title: dgettext("settings", "Backups"), client_ip: Helpers.client_ip(socket))
     |> load()}
  end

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

      {:ok, _} ->
        {:noreply, socket |> Feedback.put_success({"Backup erstellt.", "Backup created."}) |> load()}

      {:error, error} ->
        {:noreply, socket |> Feedback.put_error(error) |> load()}
    end
  end

  def handle_event("backup_test", _params, socket) do
    case ExternalBackup.run_restore_test(socket.assigns.current_actor.tenant_id) do
      {:ok, %{skipped: true}} ->
        {:noreply, socket |> Feedback.put_success({"Restore-Test übersprungen.", "Restore test skipped."}) |> load()}

      {:ok, %{backup_name: name}} ->
        {:noreply,
         socket
         |> Feedback.put_success({"Restore-Test erfolgreich: #{name}.", "Restore test successful: #{name}."})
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
           {"Restore-Drill bestanden · Schema v#{result.schema_version} · #{result.quick_check}",
            "Restore drill passed · schema v#{result.schema_version} · #{result.quick_check}"}
         )
         |> load()}

      result ->
        {:noreply,
         socket
         |> put_flash(:error, %{
           message:
             ReviewRelayWeb.I18n.tr(socket.assigns.locale, "Restore-Drill fehlgeschlagen.", "Restore drill failed."),
           detail: result.error
         })
         |> load()}
    end
  end

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        keep_hint: assigns.backup && dgettext("settings", "Leave blank to keep the stored value."),
        f_locale: assigns.locale
      )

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

      <.section
        id="external"
        class="admSection admCollapsible"
        open
        title={dgettext("settings", "External backups")}
        description={
          dgettext(
            "settings",
            "Backs up ReviewRelay encrypted to WebDAV or S3-compatible storage. Keep the backup passphrase outside ReviewRelay."
          )
        }
      >
        <:status>
          <%= cond do %>
            <% !(@backup && @backup.enabled) -> %>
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
        </:status>
        <div :if={@backup && @backup.enabled} class="admSectionToolbar">
          <button class="button secondary sm" type="button" phx-click="backup_run" phx-disable-with="…">
            {dgettext("settings", "Run backup now")}
          </button>
          <button class="button ghost sm" type="button" phx-click="backup_test" phx-disable-with="…">
            {dgettext("settings", "Test restore")}
          </button>
        </div>
        <div class="admSectionBody admFlush">
          <div :if={@backup} class="admDisclosureBody admNoBorder">
            <.fact_list items={[
              {dgettext("settings", "Last backup"), ReviewRelayWeb.Format.date_time(@backup.last_backup_at, @locale)},
              {dgettext("settings", "Last restore test"),
               ReviewRelayWeb.Format.date_time(@backup.last_restore_test_at, @locale)}
            ]} />
            <details :if={@backup.last_error} class="admTech">
              <summary>{dgettext("settings", "Show last error")}</summary>
              <pre>{@backup.last_error}</pre>
            </details>
          </div>
          <.empty_state :if={!@backup} title={dgettext("settings", "No external backup target yet")}>
            {dgettext(
              "settings",
              "Without an external target, backups only exist when you download them manually above."
            )}
          </.empty_state>
          <details class="admDisclosure admAdd" open={!@backup}>
            <summary>
              <span class="admAddLabel">
                {if @backup, do: dgettext("settings", "Edit target"), else: dgettext("settings", "Set up target")}
              </span>
              <span class="admChevron" aria-hidden="true"></span>
            </summary>
            <form id="backup-settings" phx-submit="backup_save" class="admDisclosureBody admBackupForm">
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
          </details>
        </div>
      </.section>

      <.section
        id="restore-check"
        class="admSection admCollapsible"
        title={dgettext("settings", "Restore check")}
        description={dgettext("settings", "Verifies that a backup can be restored and read successfully.")}
      >
        <:status>
          <.status_pill :if={@last_drill} tone={SettingsLabels.drill_tone(@last_drill.status)}>
            {SettingsLabels.drill_label(@last_drill.status)}
          </.status_pill>
          <.status_pill :if={!@last_drill}>{dgettext("settings", "Never checked")}</.status_pill>
        </:status>
        <div class="admSectionToolbar">
          <button class="button secondary sm" type="button" phx-click="restore_drill" phx-disable-with="…">
            {dgettext("settings", "Check now")}
          </button>
        </div>
        <div class="admSectionBody admFlush">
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
        </div>
      </.section>
    </Layouts.settings>
    """
  end
end
