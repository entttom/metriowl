defmodule ReviewRelayWeb.SettingsLive.Support do
  @moduledoc """
  Tickets & signal sources (port of `src/app/settings/support/page.tsx` plus `support_save`/`support_delete` of
  `/api/platform` and `issue_save`/`issue_sync`/`telemetry_save`/`telemetry_sync`/`status_save` of `/api/operations`).

  Telemetry integrations belong to the Public area; this page lists them and triggers the documented
  `ReviewRelay.Public.Handoffs.sync_telemetry/1`. Saving a telemetry source needs a Public contract (see "Wünsche").

  `/settings/support` is an overview of the four areas; each opens on its own page (`/settings/support/integrations`,
  `/settings/support/issues`, `/settings/support/telemetry`, `/settings/support/status`) with a back link to the
  overview. Every entry of the four lists opens on its own page (`…/integrations/:id`, `…/issues/:id`,
  `…/telemetry/:id`, `…/status/:id`) where it is changed, disabled or deleted.
  """
  use ReviewRelayWeb, :live_view

  alias ReviewRelay.Public.TelemetryIntegration
  alias ReviewRelay.Reviews.App
  alias ReviewRelay.Settings.{Contracts, IssueIntegration, IssueSync, ServiceStatus, ServiceStatusIntegration}
  alias ReviewRelay.Settings.SupportTickets
  alias ReviewRelayWeb.{Feedback, SettingsLabels}
  alias ReviewRelayWeb.SettingsLive.Helpers

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(integration_id: nil, entry_id: nil, ingest_secret: nil)
     |> ReviewRelayWeb.StepUpGuard.assign_state()
     |> load()}
  end

  @impl true
  def handle_params(%{"id" => id}, _uri, %{assigns: %{live_action: :edit}} = socket) do
    socket = socket |> assign(integration_id: id, entry_id: nil) |> assign_integration()

    case socket.assigns.integration do
      nil -> raise ReviewRelayWeb.SettingsLive.NotFoundError
      integration -> {:noreply, assign(socket, page_title: integration.name)}
    end
  end

  def handle_params(%{"id" => id}, _uri, socket) do
    socket = socket |> assign(integration_id: nil, entry_id: id) |> assign_integration()

    case socket.assigns.entry do
      nil -> raise ReviewRelayWeb.SettingsLive.NotFoundError
      entry -> {:noreply, assign(socket, page_title: entry.name)}
    end
  end

  def handle_params(_params, _uri, socket) do
    {:noreply,
     socket
     |> assign(integration_id: nil, entry_id: nil, page_title: title(socket.assigns.live_action))
     |> assign_integration()}
  end

  # The list an entry page (`live_action`) takes its entry from, and the list page it leads back to.
  @entry_lists %{issue: :issues, telemetry_source: :telemetry, status_source: :status_sources}

  defp list_path(:issue), do: ~p"/settings/support/issues"
  defp list_path(:telemetry_source), do: ~p"/settings/support/telemetry"
  defp list_path(:status_source), do: ~p"/settings/support/status"
  defp list_path(_), do: ~p"/settings/support/integrations"

  defp title(:integrations), do: dgettext("settings", "Support tickets")
  defp title(:issues), do: dgettext("settings", "Development issues (GitHub, Jira, Linear)")
  defp title(:telemetry), do: dgettext("settings", "Telemetry & crash signals")
  defp title(:status), do: dgettext("settings", "Status sources")
  defp title(_), do: dgettext("settings", "Tickets & signal sources")

  defp overview_back, do: %{href: ~p"/settings/support", label: dgettext("settings", "Tickets & signal sources")}

  # The support integration (`integration`) or the issue integration / telemetry source / status source (`entry`)
  # of the subpage – nil on the lists –, re-picked after every reload.
  defp assign_integration(%{assigns: %{integration_id: id, support: support}} = socket) do
    entry_id = socket.assigns.entry_id
    list = Map.get(@entry_lists, socket.assigns[:live_action])

    entry = entry_id && list && Enum.find(socket.assigns[list], &(&1.id == entry_id))

    # An issue integration that is still linked (reviews, feature requests, known issues) cannot be deleted.
    links =
      if entry && socket.assigns.live_action == :issue,
        do: IssueSync.link_count(socket.assigns.current_actor.tenant_id, entry.id),
        else: 0

    assign(socket, integration: id && Enum.find(support, &(&1.id == id)), entry: entry, entry_links: links)
  end

  defp load(socket) do
    actor = socket.assigns.current_actor
    tenant_id = actor.tenant_id
    opts = ReviewRelay.Tenancy.opts(actor)
    apps = App |> Ash.read!(opts) |> Enum.sort_by(&String.downcase(&1.name))

    assign(socket,
      apps: apps,
      app_names: Map.new(apps, &{&1.id, &1.name}),
      support: SupportTickets.list(tenant_id),
      issues: IssueIntegration |> Ash.Query.sort(name: :asc) |> Ash.read!(opts),
      telemetry: TelemetryIntegration |> Ash.Query.sort(name: :asc) |> Ash.read!(opts),
      status_sources: ServiceStatusIntegration |> Ash.Query.sort(name: :asc) |> Ash.read!(opts),
      summary: ReviewRelay.Onboarding.summary(tenant_id, actor.user_id)
    )
    |> assign_integration()
  end

  defp app_name(names, id), do: (id && names[id]) || dgettext("settings", "All apps")

  # "App · 3 tickets" under a support integration.
  defp support_meta(names, s),
    do: "#{app_name(names, s.app_id)} · #{dngettext("settings", "1 ticket", "%{count} tickets", s.ticket_count)}"

  # "App · GitHub · owner/repo" under an issue integration.
  defp issue_meta(names, x) do
    target = x.repo || x.project_key || x.team_id

    "#{app_name(names, x.app_id)} · #{SettingsLabels.provider_label(x.provider)}" <>
      if(target, do: " · #{target}", else: "")
  end

  # "App · Sentry · vor 5 Min." under a telemetry source.
  defp telemetry_source_meta(names, x, locale) do
    "#{app_name(names, x.app_id)} · #{SettingsLabels.provider_label(x.provider)}" <>
      if(x.last_sync_at, do: " · #{ReviewRelayWeb.Format.relative(x.last_sync_at, locale)}", else: "")
  end

  # One-line summaries of the overview rows.
  defp support_overview_meta([]), do: dgettext("settings", "No support integration yet")

  defp support_overview_meta(support) do
    tickets = support |> Enum.map(&(&1.ticket_count || 0)) |> Enum.sum()

    "#{dngettext("settings", "1 integration", "%{count} integrations", length(support))} · " <>
      dngettext("settings", "1 ticket", "%{count} tickets", tickets)
  end

  defp providers_meta([], empty), do: empty

  defp providers_meta(sources, _empty) do
    sources |> Enum.map(&SettingsLabels.provider_label(&1.provider)) |> Enum.uniq() |> Enum.join(" · ")
  end

  defp telemetry_meta([], _locale), do: dgettext("settings", "No telemetry source yet")

  defp telemetry_meta(telemetry, locale) do
    synced = telemetry |> Enum.map(& &1.last_sync_at) |> Enum.reject(&is_nil/1) |> Enum.max(DateTime, fn -> nil end)
    providers = providers_meta(telemetry, nil)

    if synced,
      do:
        "#{providers} · #{dgettext("settings", "Last synced %{when}", when: ReviewRelayWeb.Format.relative(synced, locale))}",
      else: "#{providers} · #{dgettext("settings", "Not synced yet")}"
  end

  @impl true
  def handle_event("support_save", params, socket) do
    guard_update(socket, params, fn socket ->
      actor = socket.assigns.current_actor

      input = %{
        id: params["integrationId"],
        app_id: params["appId"],
        name: params["name"],
        endpoint: params["endpoint"],
        token: params["token"],
        clear_token: Helpers.checked?(params, "clearToken"),
        status_url_template: params["statusUrlTemplate"],
        clear_status_url_template: Helpers.checked?(params, "clearStatusUrlTemplate"),
        enabled: Helpers.checked?(params, "enabled")
      }

      respond(
        socket,
        SupportTickets.save(actor.tenant_id, actor, input),
        {"Support-Integration gespeichert.", "Support integration saved."},
        form_id(params, "support")
      )
    end)
  end

  def handle_event("support_delete", %{"id" => id}, socket) do
    actor = socket.assigns.current_actor

    case SupportTickets.delete(actor.tenant_id, actor, id) do
      {:ok, name} ->
        {:noreply,
         socket
         |> Feedback.put_success({"Support-Integration „#{name}“ gelöscht.", "Support integration “#{name}” deleted."})
         |> push_navigate(to: ~p"/settings/support/integrations")}

      {:error, error} ->
        {:noreply, Feedback.put_error(socket, error)}
    end
  end

  def handle_event("issue_save", params, socket) do
    guard_update(socket, params, fn socket ->
      actor = socket.assigns.current_actor

      input = %{
        id: params["integrationId"],
        app_id: params["appId"],
        provider: params["provider"],
        name: params["name"],
        base_url: params["baseUrl"],
        repo: params["repo"],
        project_key: params["projectKey"],
        team_id: params["teamId"],
        token: params["token"],
        enabled: Helpers.checked?(params, "enabled")
      }

      respond(
        socket,
        IssueSync.save(actor.tenant_id, actor, input),
        {"Issue-Integration gespeichert.", "Issue integration saved."},
        form_id(params, "issue")
      )
    end)
  end

  def handle_event("issue_delete", %{"id" => id}, socket) do
    actor = socket.assigns.current_actor

    deleted(
      socket,
      IssueSync.delete(actor.tenant_id, actor, id),
      fn name -> {"Issue-Integration „#{name}“ gelöscht.", "Issue integration “#{name}” deleted."} end
    )
  end

  def handle_event("telemetry_delete", %{"id" => id}, socket) do
    deleted(
      socket,
      ReviewRelay.Public.Telemetry.delete_integration(socket.assigns.current_actor, id),
      fn name -> {"Telemetry-Quelle „#{name}“ gelöscht.", "Telemetry source “#{name}” deleted."} end
    )
  end

  def handle_event("status_delete", %{"id" => id}, socket) do
    actor = socket.assigns.current_actor

    deleted(
      socket,
      ServiceStatus.delete(actor.tenant_id, actor, id),
      fn name -> {"Statusquelle „#{name}“ gelöscht.", "Status source “#{name}” deleted."} end
    )
  end

  def handle_event("issue_sync", _params, socket) do
    r = IssueSync.sync(socket.assigns.current_actor.tenant_id)

    {:noreply,
     socket
     |> Feedback.put_success(
       {"Issue-Sync abgeschlossen: #{r.checked} geprüft, #{r.changed} geändert, #{r.failed} Fehler.",
        "Issue sync finished: #{r.checked} checked, #{r.changed} changed, #{r.failed} errors."}
     )
     |> load()}
  end

  def handle_event("telemetry_sync", _params, socket) do
    case Contracts.telemetry_sync(socket.assigns.current_actor.tenant_id) do
      {:ok, r} ->
        signals = r[:signals] || 0
        linked = r[:linked] || 0
        failed = r[:failed] || 0

        {:noreply,
         socket
         |> Feedback.put_success(
           {"Telemetry synchronisiert: #{signals} Signale, #{linked} neue Review-Verknüpfungen, #{failed} Fehler.",
            "Telemetry synced: #{signals} signals, #{linked} new review links, #{failed} errors."}
         )
         |> load()}

      {:error, error} ->
        {:noreply, Feedback.put_error(socket, error)}
    end
  end

  def handle_event("telemetry_save", params, socket) do
    guard_update(socket, params, fn socket ->
      actor = socket.assigns.current_actor

      input = %{
        id: params["integrationId"],
        app_id: params["appId"],
        provider: params["provider"] || "generic",
        name: params["name"],
        base_url: params["baseUrl"],
        project_key: params["projectKey"],
        app_key: params["appKey"],
        auth: params["auth"],
        clear_auth: Helpers.checked?(params, "clearAuth"),
        rotate_ingest_secret: Helpers.checked?(params, "rotateIngestSecret"),
        enabled: Helpers.checked?(params, "enabled")
      }

      case Contracts.call(:telemetry_save, [actor.tenant_id, actor, input]) do
        # `save_integration/2` writes the audit event `operations.telemetry_saved` itself.
        {:ok, result} ->
          id = result[:id]
          secret = result[:ingest_secret]
          secret_info = secret && %{secret: secret, endpoint: "/api/telemetry/ingest/#{actor.tenant_slug}/#{id}"}

          {:noreply,
           socket
           |> assign(:ingest_secret, secret_info)
           |> ReviewRelayWeb.FormReset.reset(form_id(params, "telemetry"))
           |> Feedback.put_success({"Telemetry-Integration gespeichert.", "Telemetry integration saved."})
           |> load()
           |> leave_if_gone()}

        {:error, error} ->
          {:noreply, socket |> Feedback.put_error(error) |> load() |> leave_if_gone()}
      end
    end)
  end

  def handle_event("status_save", params, socket) do
    guard_update(socket, params, fn socket ->
      actor = socket.assigns.current_actor

      input = %{
        id: params["integrationId"],
        app_id: params["appId"],
        name: params["name"],
        provider: params["provider"],
        url: params["url"],
        auth: params["auth"],
        clear_auth: Helpers.checked?(params, "clearAuth"),
        enabled: Helpers.checked?(params, "enabled")
      }

      respond(
        socket,
        ServiceStatus.save(actor.tenant_id, actor, input),
        {"Status-Integration gespeichert.", "Status integration saved."},
        form_id(params, "status")
      )
    end)
  end

  defp respond(socket, {:ok, _}, message, form_id) do
    {:noreply,
     socket
     |> ReviewRelayWeb.FormReset.reset(form_id)
     |> Feedback.put_success(message)
     |> load()
     |> leave_if_gone()}
  end

  defp respond(socket, {:error, error}, _message, _form_id),
    do: {:noreply, socket |> Feedback.put_error(error) |> load() |> leave_if_gone()}

  # DOM id of the submitting form: the "add" form of a list page (no id in the params) or the entry's own form.
  # After a success it is set back to what the server rendered (typed secrets and one-off checkboxes are gone).
  defp form_id(params, kind) do
    case params["integrationId"] do
      id when id in [nil, ""] -> "#{kind}-new"
      id -> "#{kind}-form-#{id}"
    end
  end

  # Changing an existing entry can point its stored credentials at another host, so it needs the password / 2FA
  # confirmation like the other credential pages; adding a new entry (no id) does not.
  defp guard_update(socket, params, fun) do
    if params["integrationId"] in [nil, ""],
      do: fun.(socket),
      else: ReviewRelayWeb.StepUpGuard.run(socket, params, fun)
  end

  # After a delete the entry's page is gone: back to its list with the flash.
  defp deleted(socket, {:ok, name}, message) do
    {:noreply,
     socket |> Feedback.put_success(message.(name)) |> push_navigate(to: list_path(socket.assigns.live_action))}
  end

  defp deleted(socket, {:error, error}, _message),
    do: {:noreply, socket |> Feedback.put_error(error) |> load() |> leave_if_gone()}

  # On an entry's own page: follow a rename in the tab title; back to the list when it was removed meanwhile.
  defp leave_if_gone(%{assigns: %{live_action: :edit, integration: nil}} = socket),
    do: push_navigate(socket, to: list_path(:edit))

  defp leave_if_gone(%{assigns: %{live_action: :edit, integration: integration}} = socket),
    do: assign(socket, page_title: integration.name)

  defp leave_if_gone(%{assigns: %{live_action: action, entry: nil}} = socket)
       when is_map_key(@entry_lists, action),
       do: push_navigate(socket, to: list_path(action))

  defp leave_if_gone(%{assigns: %{live_action: action, entry: entry}} = socket)
       when is_map_key(@entry_lists, action),
       do: assign(socket, page_title: entry.name)

  defp leave_if_gone(socket), do: socket

  @impl true
  def render(%{integration: %{}} = assigns) do
    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={@integration.name}
      description={support_meta(@app_names, @integration)}
      back={%{href: ~p"/settings/support/integrations", label: dgettext("settings", "Support tickets")}}
    >
      <:actions><.active_pill enabled={@integration.enabled} /></:actions>

      <form phx-submit="support_save" class="admForm admStack" id={"support-form-#{@integration.id}"}>
        <input type="hidden" name="integrationId" value={@integration.id} />

        <.adm_section id="support-general" title={dgettext("settings", "General")}>
          <div class="admGrid2">
            <.field label="App"><.app_select apps={@apps} selected={@integration.app_id} /></.field>
            <.field label={dgettext("settings", "Name")} error={dgettext("settings", "Please enter a name.")}>
              <input name="name" required maxlength="100" value={@integration.name} autocomplete="off" />
            </.field>
          </div>
          <.check_field name="enabled" label={dgettext("settings", "Active")} checked={@integration.enabled} />
        </.adm_section>

        <.adm_section id="support-connection" title={dgettext("settings", "Connection")}>
          <.secret_field
            locale={@locale}
            label={dgettext("settings", "Create endpoint")}
            name="endpoint"
            configured
            placeholder="https://support.example/api/tickets"
            hint={dgettext("settings", "Stored encrypted and never shown.")}
          />
          <.secret_field
            locale={@locale}
            label={dgettext("settings", "Status URL template")}
            name="statusUrlTemplate"
            configured={@integration.has_status_url}
            placeholder="https://support.example/tickets/{id}"
            clear_name="clearStatusUrlTemplate"
            clear_label={dgettext("settings", "Remove stored template")}
          />
          <.secret_field
            locale={@locale}
            label="Bearer Token"
            name="token"
            configured={@integration.has_token}
            clear_name="clearToken"
            clear_label={dgettext("settings", "Remove stored token")}
          />
        </.adm_section>

        <ReviewRelayWeb.SecurityComponents.step_up_fields
          actor={@current_actor}
          locale={@locale}
          active={@step_up_active}
        />

        <div class="admSaveBar">
          <button class="button" type="submit">{dgettext("settings", "Save")}</button>
        </div>
      </form>

      <.adm_section id="support-delete" tone="danger" title={dgettext("settings", "Danger zone")}>
        <div class="admDangerRow">
          <div>
            <strong>{dgettext("settings", "Delete integration")}</strong>
            <p class="fieldHint">
              {if @integration.ticket_count > 0,
                do:
                  dgettext(
                    "settings",
                    "Linked to %{count} ticket(s), so it cannot be deleted. Disable the integration instead – the ticket links are kept.",
                    count: @integration.ticket_count
                  ),
                else: dgettext("settings", "Permanently removes the integration and its credentials.")}
            </p>
          </div>
          <button
            :if={@integration.ticket_count == 0}
            class="button danger"
            type="button"
            phx-click="support_delete"
            phx-value-id={@integration.id}
            data-confirm={
              dgettext("settings", "Permanently delete the support integration “%{name}”?", name: @integration.name)
            }
          >
            {dgettext("settings", "Delete")}
          </button>
        </div>
      </.adm_section>
    </Layouts.settings>
    """
  end

  def render(%{live_action: :issue, entry: %{}} = assigns) do
    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={@entry.name}
      description={issue_meta(@app_names, @entry)}
      back={%{href: list_path(:issue), label: title(:issues)}}
    >
      <:actions><.active_pill enabled={@entry.enabled} /></:actions>

      <form phx-submit="issue_save" class="admForm admStack" id={"issue-form-#{@entry.id}"}>
        <input type="hidden" name="integrationId" value={@entry.id} />
        <input type="hidden" name="provider" value={@entry.provider} />

        <.adm_section id="issue-general" title={dgettext("settings", "General")}>
          <div class="admGrid2">
            <.field label="App"><.app_select apps={@apps} selected={@entry.app_id} /></.field>
            <.field label={dgettext("settings", "Name")} error={dgettext("settings", "Please enter a name.")}>
              <input name="name" required maxlength="100" value={@entry.name} autocomplete="off" />
            </.field>
          </div>
          <.check_field name="enabled" label={dgettext("settings", "Active")} checked={@entry.enabled} />
        </.adm_section>

        <.adm_section
          id="issue-connection"
          title={dgettext("settings", "Connection")}
          description={SettingsLabels.provider_label(@entry.provider)}
        >
          <div class="admGrid2">
            <.field
              :if={@entry.provider == "github"}
              label={dgettext("settings", "GitHub repository")}
              error={dgettext("settings", "Expected: owner/repository")}
            >
              <input
                name="repo"
                required
                value={@entry.repo}
                placeholder="owner/repo"
                pattern="[A-Za-z0-9_.\-]+/[A-Za-z0-9_.\-]+"
                autocomplete="off"
                spellcheck="false"
                class="admMono"
              />
            </.field>
            <.field
              :if={@entry.provider != "github"}
              label={dgettext("settings", "Base URL")}
              optional={if @entry.provider == "linear", do: dgettext("settings", "optional")}
              error={dgettext("settings", "Please enter a full https URL.")}
            >
              <input
                name="baseUrl"
                type="url"
                required={@entry.provider == "jira"}
                value={@entry.base_url}
                autocomplete="off"
                spellcheck="false"
              />
            </.field>
            <.field :if={@entry.provider == "jira"} label={dgettext("settings", "Jira project key")}>
              <input name="projectKey" value={@entry.project_key} autocomplete="off" spellcheck="false" />
            </.field>
            <.field :if={@entry.provider == "linear"} label={dgettext("settings", "Linear team ID")}>
              <input name="teamId" value={@entry.team_id} autocomplete="off" spellcheck="false" />
            </.field>
          </div>
          <.secret_field
            locale={@locale}
            label={dgettext("settings", "Token / authorization")}
            name="token"
            configured
            hint={dgettext("settings", "Stored encrypted and never shown.")}
          />
        </.adm_section>

        <ReviewRelayWeb.SecurityComponents.step_up_fields
          actor={@current_actor}
          locale={@locale}
          active={@step_up_active}
        />

        <div class="admSaveBar">
          <button class="button" type="submit">{dgettext("settings", "Save")}</button>
        </div>
      </form>

      <.delete_section
        id="issue-delete"
        event="issue_delete"
        entry={@entry}
        title={dgettext("settings", "Delete integration")}
        blocked={@entry_links > 0}
        hint={
          if @entry_links > 0,
            do:
              dgettext(
                "settings",
                "Still linked to %{count} issue(s), so it cannot be deleted. Disable the integration instead – the links are kept.",
                count: @entry_links
              ),
            else: dgettext("settings", "Permanently removes the integration and its credentials.")
        }
        confirm={dgettext("settings", "Permanently delete the issue integration “%{name}”?", name: @entry.name)}
      />
    </Layouts.settings>
    """
  end

  def render(%{live_action: :telemetry_source, entry: %{}} = assigns) do
    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={@entry.name}
      description={telemetry_source_meta(@app_names, @entry, @locale)}
      back={%{href: list_path(:telemetry_source), label: title(:telemetry)}}
    >
      <:actions><.sync_pill source={@entry} /></:actions>

      <div :if={@entry.last_error} class="notice bad" role="status">
        <strong>{dgettext("settings", "The last synchronization failed")}</strong>
        <details id={"telemetry-#{@entry.id}-error"} class="admTech" phx-mounted={JS.ignore_attributes("open")}>
          <summary>{dgettext("settings", "Show last error")}</summary>
          <pre>{@entry.last_error}</pre>
        </details>
      </div>

      <.ingest_secret_notice secret={@ingest_secret} />

      <form phx-submit="telemetry_save" class="admForm admStack" id={"telemetry-form-#{@entry.id}"}>
        <input type="hidden" name="integrationId" value={@entry.id} />
        <input type="hidden" name="provider" value={@entry.provider} />

        <.adm_section id="telemetry-general" title={dgettext("settings", "General")}>
          <div class="admGrid2">
            <.field label="App"><.app_select apps={@apps} selected={@entry.app_id} /></.field>
            <.field label={dgettext("settings", "Name")} error={dgettext("settings", "Please enter a name.")}>
              <input name="name" required maxlength="100" value={@entry.name} autocomplete="off" />
            </.field>
          </div>
          <.check_field name="enabled" label={dgettext("settings", "Active")} checked={@entry.enabled} />
        </.adm_section>

        <.adm_section
          id="telemetry-connection"
          title={dgettext("settings", "Connection")}
          description={SettingsLabels.provider_label(@entry.provider)}
        >
          <div class="admGrid3">
            <.field
              label={dgettext("settings", "Base URL")}
              optional={dgettext("settings", "optional")}
              error={dgettext("settings", "Please enter a full https URL.")}
            >
              <input name="baseUrl" type="url" value={@entry.base_url} autocomplete="off" spellcheck="false" />
            </.field>
            <.field label={dgettext("settings", "Project key")}>
              <input
                name="projectKey"
                value={@entry.project_key}
                placeholder="org/project"
                autocomplete="off"
                spellcheck="false"
              />
            </.field>
            <.field label={dgettext("settings", "App key")}>
              <input name="appKey" value={@entry.app_key} autocomplete="off" spellcheck="false" />
            </.field>
          </div>
          <.secret_field
            locale={@locale}
            label={dgettext("settings", "API / OAuth token")}
            name="auth"
            configured={@entry.auth_encrypted not in [nil, ""]}
            hint={dgettext("settings", "Stored encrypted and never shown.")}
            clear_name="clearAuth"
            clear_label={dgettext("settings", "Remove stored token")}
          />
          <div :if={@entry.provider == "generic" and @entry.ingest_secret_hash} class="admField">
            <span class="admLabel">{dgettext("settings", "Ingest endpoint")}</span>
            <code class="admSecretCode">/api/telemetry/ingest/{@current_actor.tenant_slug}/{@entry.id}</code>
            <small class="fieldHint admHint">
              {dgettext(
                "settings",
                "The ingest secret is shown only once, right after it was issued, and cannot be displayed again."
              )}
            </small>
            <.check_field
              name="rotateIngestSecret"
              label={dgettext("settings", "Issue a new ingest secret")}
              description={dgettext("settings", "The current secret stops working as soon as you save.")}
            />
          </div>
        </.adm_section>

        <ReviewRelayWeb.SecurityComponents.step_up_fields
          actor={@current_actor}
          locale={@locale}
          active={@step_up_active}
        />

        <div class="admSaveBar">
          <button class="button" type="submit">{dgettext("settings", "Save")}</button>
        </div>
      </form>

      <.delete_section
        id="telemetry-delete"
        event="telemetry_delete"
        entry={@entry}
        title={dgettext("settings", "Delete source")}
        hint={dgettext("settings", "Permanently removes the source, its credentials and the signals collected from it.")}
        confirm={dgettext("settings", "Permanently delete the telemetry source “%{name}”?", name: @entry.name)}
      />
    </Layouts.settings>
    """
  end

  def render(%{live_action: :status_source, entry: %{}} = assigns) do
    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={@entry.name}
      description={"#{app_name(@app_names, @entry.app_id)} · #{SettingsLabels.provider_label(@entry.provider)}"}
      back={%{href: list_path(:status_source), label: title(:status)}}
    >
      <:actions><.active_pill enabled={@entry.enabled} /></:actions>

      <form phx-submit="status_save" class="admForm admStack" id={"status-form-#{@entry.id}"}>
        <input type="hidden" name="integrationId" value={@entry.id} />

        <.adm_section id="status-general" title={dgettext("settings", "General")}>
          <div class="admGrid2">
            <.field label="App" optional={dgettext("settings", "optional")}>
              <.app_select apps={@apps} selected={@entry.app_id} required={false} />
            </.field>
            <.field label={dgettext("settings", "Name")} error={dgettext("settings", "Please enter a name.")}>
              <input name="name" required maxlength="100" value={@entry.name} autocomplete="off" />
            </.field>
          </div>
          <.check_field name="enabled" label={dgettext("settings", "Active")} checked={@entry.enabled} />
        </.adm_section>

        <.adm_section id="status-connection" title={dgettext("settings", "Connection")}>
          <div class="admGrid2">
            <.field label={dgettext("settings", "Provider")}>
              <select name="provider">
                <option :for={{value, label} <- status_providers()} value={value} selected={value == @entry.provider}>
                  {label}
                </option>
              </select>
            </.field>
            <.field
              label={dgettext("settings", "Status URL")}
              error={dgettext("settings", "Please enter a full https URL.")}
            >
              <input name="url" type="url" required value={@entry.url} autocomplete="off" spellcheck="false" />
            </.field>
          </div>
          <.secret_field
            locale={@locale}
            label={dgettext("settings", "Authorization")}
            name="auth"
            configured={@entry.auth_encrypted not in [nil, ""]}
            hint={dgettext("settings", "Stored encrypted and never shown.")}
            clear_name="clearAuth"
            clear_label={dgettext("settings", "Remove stored authorization")}
          />
        </.adm_section>

        <ReviewRelayWeb.SecurityComponents.step_up_fields
          actor={@current_actor}
          locale={@locale}
          active={@step_up_active}
        />

        <div class="admSaveBar">
          <button class="button" type="submit">{dgettext("settings", "Save")}</button>
        </div>
      </form>

      <.delete_section
        id="status-delete"
        event="status_delete"
        entry={@entry}
        title={dgettext("settings", "Delete status source")}
        hint={dgettext("settings", "Permanently removes the source and the incidents it reported.")}
        confirm={dgettext("settings", "Permanently delete the status source “%{name}”?", name: @entry.name)}
      />
    </Layouts.settings>
    """
  end

  def render(%{live_action: :integrations} = assigns) do
    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={dgettext("settings", "Support tickets")}
      description={
        dgettext(
          "settings",
          "Connect a support system over HTTP to create tickets from reviews and track their status."
        )
      }
      back={overview_back()}
    >
      <:actions><.count_pill count={Enum.count(@support, & &1.enabled)} /></:actions>

      <.adm_section id="support" flush title={dgettext("settings", "Integrations")}>
        <div :if={@support != []} class="admList">
          <.link_row :for={s <- @support} id={"support-#{s.id}"} navigate={~p"/settings/support/integrations/#{s.id}"}>
            <:title>{s.name}</:title>
            <:meta>{support_meta(@app_names, s)}</:meta>
            <:status><.active_pill enabled={s.enabled} /></:status>
          </.link_row>
        </div>
        <.empty_state :if={@support == [] and @apps != []} title={dgettext("settings", "No support integration yet")}>
          {dgettext("settings", "With an integration the team creates a ticket straight from a review.")}
        </.empty_state>
        <.no_apps :if={@support == [] and @apps == []} />
        <details
          :if={@apps != []}
          id="support-add-1"
          class="admDisclosure admAdd"
          phx-mounted={JS.ignore_attributes("open")}
          open={@support == []}
        >
          <summary>
            <span class="admAddLabel">{dgettext("settings", "Add integration")}</span><span
              class="admChevron"
              aria-hidden="true"
            ></span>
          </summary>
          <form phx-submit="support_save" class="admDisclosureBody" id="support-new">
            <div class="admGrid2">
              <.field label="App"><.app_select apps={@apps} /></.field>
              <.field label={dgettext("settings", "Name")} error={dgettext("settings", "Please enter a name.")}>
                <input name="name" required maxlength="100" autocomplete="off" />
              </.field>
              <.field
                label={dgettext("settings", "Create endpoint")}
                hint={dgettext("settings", "ReviewRelay sends a POST with the review data here.")}
                error={dgettext("settings", "Please enter a full https URL.")}
              >
                <input
                  name="endpoint"
                  type="url"
                  required
                  placeholder="https://support.example/api/tickets"
                  autocomplete="off"
                  spellcheck="false"
                />
              </.field>
              <.field
                label={dgettext("settings", "Status URL template")}
                optional={dgettext("settings", "optional")}
                hint={dgettext("settings", "Placeholder {id}")}
              >
                <input
                  name="statusUrlTemplate"
                  placeholder="https://support.example/tickets/{id}"
                  autocomplete="off"
                  spellcheck="false"
                />
              </.field>
            </div>
            <.field
              label="Bearer Token"
              optional={dgettext("settings", "optional")}
              hint={dgettext("settings", "Stored encrypted.")}
            >
              <input name="token" type="password" autocomplete="new-password" spellcheck="false" />
            </.field>
            <.check_field name="enabled" label={dgettext("settings", "Active")} checked />
            <div class="admRowActions">
              <button class="button" type="submit">{dgettext("settings", "Add integration")}</button>
            </div>
          </form>
        </details>
      </.adm_section>
    </Layouts.settings>
    """
  end

  def render(%{live_action: :issues} = assigns) do
    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={dgettext("settings", "Development issues (GitHub, Jira, Linear)")}
      description={dgettext("settings", "Create development issues from reviews and synchronize their status back.")}
      back={overview_back()}
    >
      <:actions><.count_pill count={Enum.count(@issues, & &1.enabled)} /></:actions>

      <.adm_section id="issues" flush title={dgettext("settings", "Integrations")}>
        <:action :if={@issues != []}>
          <button class="button secondary sm" type="button" phx-click="issue_sync" phx-disable-with="…">
            {dgettext("settings", "Sync issue status")}
          </button>
        </:action>
        <div :if={@issues != []} class="admList">
          <.link_row :for={x <- @issues} id={"issue-#{x.id}"} navigate={~p"/settings/support/issues/#{x.id}"}>
            <:title>{x.name}</:title>
            <:meta>{issue_meta(@app_names, x)}</:meta>
            <:status><.active_pill enabled={x.enabled} /></:status>
          </.link_row>
        </div>
        <.empty_state :if={@issues == [] and @apps != []} title={dgettext("settings", "No development integration yet")}>
          {dgettext("settings", "For GitHub, the GitHub App under Integrations › GitHub is often enough.")}
        </.empty_state>
        <.no_apps :if={@issues == [] and @apps == []} />
        <details
          :if={@apps != []}
          id="support-add-2"
          class="admDisclosure admAdd"
          phx-mounted={JS.ignore_attributes("open")}
          open={@issues == []}
        >
          <summary>
            <span class="admAddLabel">{dgettext("settings", "Add integration")}</span><span
              class="admChevron"
              aria-hidden="true"
            ></span>
          </summary>
          <form phx-submit="issue_save" class="admDisclosureBody" id="issue-new">
            <div class="admGrid3">
              <.field label="App"><.app_select apps={@apps} /></.field>
              <.field label={dgettext("settings", "Provider")}>
                <select name="provider">
                  <option value="github">GitHub</option>
                  <option value="jira">Jira</option>
                  <option value="linear">Linear</option>
                </select>
              </.field>
              <.field label={dgettext("settings", "Name")} error={dgettext("settings", "Please enter a name.")}>
                <input name="name" required autocomplete="off" />
              </.field>
              <.field label={dgettext("settings", "Base URL")} optional={dgettext("settings", "if required")}>
                <input name="baseUrl" type="url" autocomplete="off" spellcheck="false" />
              </.field>
              <.field label={dgettext("settings", "GitHub repository")} optional="GitHub">
                <input name="repo" placeholder="owner/repo" autocomplete="off" spellcheck="false" class="admMono" />
              </.field>
              <.field label={dgettext("settings", "Jira project key")} optional="Jira">
                <input name="projectKey" autocomplete="off" spellcheck="false" />
              </.field>
              <.field label={dgettext("settings", "Linear team ID")} optional="Linear">
                <input name="teamId" autocomplete="off" spellcheck="false" />
              </.field>
              <.field
                label={dgettext("settings", "Token / authorization")}
                hint={dgettext("settings", "Stored encrypted. Not needed for GitHub when the GitHub App is connected.")}
              >
                <input type="password" name="token" autocomplete="new-password" />
              </.field>
            </div>
            <.check_field name="enabled" label={dgettext("settings", "Active")} checked />
            <div class="admRowActions">
              <button class="button" type="submit">{dgettext("settings", "Save integration")}</button>
            </div>
          </form>
        </details>
      </.adm_section>
    </Layouts.settings>
    """
  end

  def render(%{live_action: :telemetry} = assigns) do
    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={dgettext("settings", "Telemetry & crash signals")}
      description={
        dgettext(
          "settings",
          "Connect Sentry, Firebase Crashlytics or a compatible source. Matching technical signals are linked to reviews."
        )
      }
      back={overview_back()}
    >
      <:actions>
        <.count_pill
          count={Enum.count(@telemetry, & &1.enabled)}
          failing={Enum.count(@telemetry, &(&1.enabled and &1.last_error != nil))}
        />
      </:actions>

      <.adm_section id="telemetry" flush title={dgettext("settings", "Sources")}>
        <:action :if={@telemetry != []}>
          <button class="button secondary sm" type="button" phx-click="telemetry_sync" phx-disable-with="…">
            {dgettext("settings", "Sync now")}
          </button>
        </:action>
        <div :if={@telemetry != []} class="admList">
          <.link_row :for={x <- @telemetry} id={"telemetry-#{x.id}"} navigate={~p"/settings/support/telemetry/#{x.id}"}>
            <:title>{x.name}</:title>
            <:meta>{telemetry_source_meta(@app_names, x, @locale)}</:meta>
            <:status><.sync_pill source={x} /></:status>
          </.link_row>
        </div>
        <.empty_state :if={@telemetry == [] and @apps != []} title={dgettext("settings", "No telemetry source yet")}>
          {dgettext("settings", "Crash signals help link reviews to technical errors faster.")}
        </.empty_state>
        <.no_apps :if={@telemetry == [] and @apps == []} />
        <.ingest_secret_notice secret={@ingest_secret} />
        <details
          :if={@apps != []}
          id="support-add-3"
          class="admDisclosure admAdd"
          phx-mounted={JS.ignore_attributes("open")}
          open={@telemetry == []}
        >
          <summary>
            <span class="admAddLabel">{dgettext("settings", "Add source")}</span><span
              class="admChevron"
              aria-hidden="true"
            ></span>
          </summary>
          <form phx-submit="telemetry_save" class="admDisclosureBody" id="telemetry-new">
            <div class="admGrid3">
              <.field label="App"><.app_select apps={@apps} /></.field>
              <.field label={dgettext("settings", "Provider")}>
                <select name="provider">
                  <option value="sentry">Sentry</option>
                  <option value="crashlytics">Firebase Crashlytics</option>
                  <option value="generic">{dgettext("settings", "Other compatible source")}</option>
                </select>
              </.field>
              <.field label={dgettext("settings", "Name")} error={dgettext("settings", "Please enter a name.")}>
                <input name="name" required placeholder="Production Sentry" autocomplete="off" />
              </.field>
              <.field label={dgettext("settings", "Base URL")} optional={dgettext("settings", "optional")}>
                <input name="baseUrl" type="url" placeholder="https://sentry.io" autocomplete="off" spellcheck="false" />
              </.field>
              <.field label={dgettext("settings", "Project key")}>
                <input name="projectKey" placeholder="org/project" autocomplete="off" spellcheck="false" />
              </.field>
              <.field label={dgettext("settings", "App key")}>
                <input name="appKey" autocomplete="off" spellcheck="false" />
              </.field>
              <.field label={dgettext("settings", "API / OAuth token")} optional={dgettext("settings", "if required")}>
                <input type="password" name="auth" autocomplete="new-password" />
              </.field>
            </div>
            <.check_field name="enabled" label={dgettext("settings", "Active")} checked />
            <div class="admRowActions">
              <button class="button" type="submit">{dgettext("settings", "Save integration")}</button>
            </div>
          </form>
        </details>
      </.adm_section>
    </Layouts.settings>
    """
  end

  def render(%{live_action: :status} = assigns) do
    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={dgettext("settings", "Status sources")}
      description={
        dgettext(
          "settings",
          "Status pages of your services and the stores. Active incidents show under Issues & releases and inform responses."
        )
      }
      back={overview_back()}
    >
      <:actions><.count_pill count={Enum.count(@status_sources, & &1.enabled)} /></:actions>

      <.adm_section id="status-sources" flush title={dgettext("settings", "Sources")}>
        <:action :if={@status_sources != []}>
          <.link class="button secondary sm" navigate="/intelligence?tab=status">{dgettext(
            "settings",
            "View current status"
          )}</.link>
        </:action>
        <div :if={@status_sources != []} class="admList">
          <.link_row :for={x <- @status_sources} id={"status-#{x.id}"} navigate={~p"/settings/support/status/#{x.id}"}>
            <:title>{x.name}</:title>
            <:meta>{app_name(@app_names, x.app_id)} · {SettingsLabels.provider_label(x.provider)}</:meta>
            <:status><.active_pill enabled={x.enabled} /></:status>
          </.link_row>
        </div>
        <.empty_state :if={@status_sources == []} title={dgettext("settings", "No status source yet")}>
          {dgettext("settings", "Without a status source ReviewRelay only detects outages from the reviews themselves.")}
        </.empty_state>
        <details
          id="support-add-4"
          class="admDisclosure admAdd"
          phx-mounted={JS.ignore_attributes("open")}
          open={@status_sources == []}
        >
          <summary>
            <span class="admAddLabel">{dgettext("settings", "Add status source")}</span><span
              class="admChevron"
              aria-hidden="true"
            ></span>
          </summary>
          <form phx-submit="status_save" class="admDisclosureBody" id="status-new">
            <div class="admGrid3">
              <.field label="App" optional={dgettext("settings", "optional")}>
                <.app_select apps={@apps} required={false} />
              </.field>
              <.field label={dgettext("settings", "Provider")}>
                <select name="provider">
                  <option :for={{value, label} <- status_providers()} value={value}>{label}</option>
                </select>
              </.field>
              <.field label={dgettext("settings", "Name")} error={dgettext("settings", "Please enter a name.")}>
                <input name="name" required autocomplete="off" />
              </.field>
              <.field
                label={dgettext("settings", "Status URL")}
                error={dgettext("settings", "Please enter a full https URL.")}
              >
                <input name="url" type="url" required autocomplete="off" spellcheck="false" />
              </.field>
              <.field label={dgettext("settings", "Authorization")} optional={dgettext("settings", "optional")}>
                <input type="password" name="auth" autocomplete="new-password" />
              </.field>
            </div>
            <.check_field name="enabled" label={dgettext("settings", "Active")} checked />
            <div class="admRowActions">
              <button class="button" type="submit">{dgettext("settings", "Save status source")}</button>
            </div>
          </form>
        </details>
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
      title={dgettext("settings", "Tickets & signal sources")}
      description={
        dgettext(
          "settings",
          "Create support and development tickets from reviews and bring in crash and status signals as context."
        )
      }
    >
      <.adm_section
        flush
        id="support-areas"
        title={dgettext("settings", "Connections")}
        description={dgettext("settings", "Open an area to configure it.")}
      >
        <div class="admList">
          <.link_row id="support-integrations-row" navigate={~p"/settings/support/integrations"}>
            <:title>{dgettext("settings", "Support tickets")}</:title>
            <:meta>{support_overview_meta(@support)}</:meta>
            <:status><.count_pill count={Enum.count(@support, & &1.enabled)} /></:status>
          </.link_row>
          <.link_row id="support-issues-row" navigate={~p"/settings/support/issues"}>
            <:title>{dgettext("settings", "Development issues (GitHub, Jira, Linear)")}</:title>
            <:meta>{providers_meta(@issues, dgettext("settings", "No development integration yet"))}</:meta>
            <:status><.count_pill count={Enum.count(@issues, & &1.enabled)} /></:status>
          </.link_row>
          <.link_row id="support-telemetry-row" navigate={~p"/settings/support/telemetry"}>
            <:title>{dgettext("settings", "Telemetry & crash signals")}</:title>
            <:meta>{telemetry_meta(@telemetry, @locale)}</:meta>
            <:status>
              <.count_pill
                count={Enum.count(@telemetry, & &1.enabled)}
                failing={Enum.count(@telemetry, &(&1.enabled and &1.last_error != nil))}
              />
            </:status>
          </.link_row>
          <.link_row id="support-status-row" navigate={~p"/settings/support/status"}>
            <:title>{dgettext("settings", "Status sources")}</:title>
            <:meta>{providers_meta(@status_sources, dgettext("settings", "No status source yet"))}</:meta>
            <:status><.count_pill count={Enum.count(@status_sources, & &1.enabled)} /></:status>
          </.link_row>
        </div>
      </.adm_section>
    </Layouts.settings>
    """
  end

  attr :count, :integer, required: true
  attr :failing, :integer, default: 0

  defp count_pill(assigns) do
    ~H"""
    <%= cond do %>
      <% @failing > 0 -> %>
        <.status_pill tone="bad">{dgettext("settings", "Error")}</.status_pill>
      <% @count > 0 -> %>
        <.status_pill tone="good">{dgettext("settings", "%{count} connected", count: @count)}</.status_pill>
      <% true -> %>
        <.status_pill tone="neutral">{dgettext("settings", "Not configured")}</.status_pill>
    <% end %>
    """
  end

  attr :secret, :map, default: nil

  # Shown once, right after a generic telemetry source got a (new) ingest secret.
  defp ingest_secret_notice(assigns) do
    ~H"""
    <div :if={@secret} class="notice warn" role="status" id="ingest-secret" tabindex="-1" phx-mounted={JS.focus()}>
      <strong>{dgettext("settings", "Generic telemetry ingest secret")}</strong>
      <p>{dgettext("settings", "Copy this secret now. ReviewRelay stores only its hash.")}</p>
      <pre>{@secret.secret}</pre>
      <p>Endpoint: <code>{@secret.endpoint}</code></p>
      <p>{dgettext("settings", "Send it as")} <code>Authorization: Bearer &lt;secret&gt;</code>.</p>
    </div>
    """
  end

  defp status_providers do
    [
      {"statuspage", "Statuspage.io"},
      {"generic", dgettext("settings", "Other compatible source")},
      {"apple", "Apple"},
      {"google", "Google"}
    ]
  end

  attr :source, :map, required: true

  # Telemetry source: disabled, failing, synced or not synced yet.
  defp sync_pill(assigns) do
    ~H"""
    <%= cond do %>
      <% !@source.enabled -> %>
        <.status_pill>{dgettext("settings", "Disabled")}</.status_pill>
      <% @source.last_error -> %>
        <.status_pill tone="bad">{dgettext("settings", "Error")}</.status_pill>
      <% @source.last_sync_at -> %>
        <.status_pill tone="good">{dgettext("settings", "Synced")}</.status_pill>
      <% true -> %>
        <.status_pill>{dgettext("settings", "Not synced yet")}</.status_pill>
    <% end %>
    """
  end

  attr :id, :string, required: true
  attr :event, :string, required: true
  attr :entry, :map, required: true
  attr :title, :string, required: true
  attr :hint, :string, required: true
  attr :confirm, :string, required: true
  attr :blocked, :boolean, default: false

  defp delete_section(assigns) do
    ~H"""
    <.adm_section id={@id} tone="danger" title={dgettext("settings", "Danger zone")}>
      <div class="admDangerRow">
        <div>
          <strong>{@title}</strong>
          <p class="fieldHint">{@hint}</p>
        </div>
        <button
          :if={!@blocked}
          class="button danger"
          type="button"
          phx-click={@event}
          phx-value-id={@entry.id}
          data-confirm={@confirm}
        >
          {dgettext("settings", "Delete")}
        </button>
      </div>
    </.adm_section>
    """
  end

  attr :enabled, :boolean, required: true

  defp active_pill(assigns) do
    ~H"""
    <.status_pill :if={@enabled} tone="good">{dgettext("settings", "Active")}</.status_pill>
    <.status_pill :if={!@enabled}>{dgettext("settings", "Disabled")}</.status_pill>
    """
  end

  attr :apps, :list, required: true
  attr :selected, :string, default: nil
  attr :required, :boolean, default: true

  defp app_select(assigns) do
    ~H"""
    <select name="appId" required={@required}>
      <option :if={!@required} value="">{dgettext("settings", "All apps")}</option>
      <option :for={a <- @apps} value={a.id} selected={a.id == @selected}>{a.name}</option>
    </select>
    """
  end

  defp no_apps(assigns) do
    ~H"""
    <.empty_state title={dgettext("settings", "Add an app first")}>
      {dgettext("settings", "Integrations always belong to an app.")}
      <.link class="link" navigate="/apps">{dgettext("settings", "Go to apps")}</.link>
    </.empty_state>
    """
  end
end
