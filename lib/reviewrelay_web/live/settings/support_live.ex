defmodule ReviewRelayWeb.SettingsLive.Support do
  @moduledoc """
  Tickets & signal sources (port of `src/app/settings/support/page.tsx` plus `support_save`/`support_delete` of
  `/api/platform` and `issue_save`/`issue_sync`/`telemetry_save`/`telemetry_sync`/`status_save` of `/api/operations`).

  Telemetry integrations belong to the Public area; this page lists them and triggers the documented
  `ReviewRelay.Public.Handoffs.sync_telemetry/1`. Saving a telemetry source needs a Public contract (see "Wünsche").

  `/settings/support` is an overview of the four areas; each opens on its own page (`/settings/support/integrations`,
  `/settings/support/issues`, `/settings/support/telemetry`, `/settings/support/status`) with a back link to the
  overview. Each support integration opens on its own page `/settings/support/integrations/:id`.
  """
  use ReviewRelayWeb, :live_view

  alias ReviewRelay.Public.TelemetryIntegration
  alias ReviewRelay.Reviews.App
  alias ReviewRelay.Settings.{Contracts, IssueSync, ServiceStatus, SupportTickets}
  alias ReviewRelayWeb.{Feedback, SettingsLabels}
  alias ReviewRelayWeb.SettingsLive.Helpers

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(integration_id: nil, ingest_secret: nil) |> load()}
  end

  @impl true
  def handle_params(%{"id" => id}, _uri, socket) do
    socket = socket |> assign(integration_id: id) |> assign_integration()

    case socket.assigns.integration do
      nil -> raise ReviewRelayWeb.SettingsLive.NotFoundError
      integration -> {:noreply, assign(socket, page_title: integration.name)}
    end
  end

  def handle_params(_params, _uri, socket) do
    {:noreply,
     socket
     |> assign(integration_id: nil, page_title: title(socket.assigns.live_action))
     |> assign_integration()}
  end

  defp title(:integrations), do: dgettext("settings", "Support tickets")
  defp title(:issues), do: dgettext("settings", "Development issues (GitHub, Jira, Linear)")
  defp title(:telemetry), do: dgettext("settings", "Telemetry & crash signals")
  defp title(:status), do: dgettext("settings", "Status sources")
  defp title(_), do: dgettext("settings", "Tickets & signal sources")

  defp overview_back, do: %{href: ~p"/settings/support", label: dgettext("settings", "Tickets & signal sources")}

  # The support integration of the subpage (nil on the list), re-picked after every reload.
  defp assign_integration(%{assigns: %{integration_id: id, support: support}} = socket),
    do: assign(socket, integration: id && Enum.find(support, &(&1.id == id)))

  defp load(socket) do
    actor = socket.assigns.current_actor
    tenant_id = actor.tenant_id
    opts = ReviewRelay.Tenancy.system_opts(tenant_id)
    apps = App |> Ash.read!(opts) |> Enum.sort_by(&String.downcase(&1.name))

    assign(socket,
      apps: apps,
      app_names: Map.new(apps, &{&1.id, &1.name}),
      support: SupportTickets.list(tenant_id),
      issues: IssueSync.list(tenant_id),
      telemetry: TelemetryIntegration |> Ash.Query.sort(name: :asc) |> Ash.read!(opts),
      status_sources: ServiceStatus.list(tenant_id),
      summary: ReviewRelay.Onboarding.summary(tenant_id, actor.user_id)
    )
    |> assign_integration()
  end

  defp app_name(names, id), do: (id && names[id]) || dgettext("settings", "All apps")

  # "App · 3 tickets" under a support integration.
  defp support_meta(names, s),
    do: "#{app_name(names, s.app_id)} · #{dngettext("settings", "1 ticket", "%{count} tickets", s.ticket_count)}"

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
      {"Support-Integration gespeichert.", "Support integration saved."}
    )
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
    actor = socket.assigns.current_actor

    input = %{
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
      {"Issue-Integration gespeichert.", "Issue integration saved."}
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
    actor = socket.assigns.current_actor

    input = %{
      app_id: params["appId"],
      provider: params["provider"] || "generic",
      name: params["name"],
      base_url: params["baseUrl"],
      project_key: params["projectKey"],
      app_key: params["appKey"],
      auth: params["auth"],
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
         |> Feedback.put_success({"Telemetry-Integration gespeichert.", "Telemetry integration saved."})
         |> load()}

      {:error, error} ->
        {:noreply, Feedback.put_error(socket, error)}
    end
  end

  def handle_event("status_save", params, socket) do
    actor = socket.assigns.current_actor

    input = %{
      app_id: params["appId"],
      name: params["name"],
      provider: params["provider"],
      url: params["url"],
      auth: params["auth"],
      enabled: Helpers.checked?(params, "enabled")
    }

    respond(
      socket,
      ServiceStatus.save(actor.tenant_id, actor, input),
      {"Status-Integration gespeichert.", "Status integration saved."}
    )
  end

  defp respond(socket, {:ok, _}, message), do: {:noreply, socket |> Feedback.put_success(message) |> load()}
  defp respond(socket, {:error, error}, _message), do: {:noreply, Feedback.put_error(socket, error)}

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
        <details :if={@apps != []} class="admDisclosure admAdd" open={@support == []}>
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
        <ul :if={@issues != []} class="admList">
          <li :for={x <- @issues} class="admRow" id={"issue-#{x.id}"}>
            <div class="admRowMain">
              <span class="admRowTitle">{x.name}<.active_pill enabled={x.enabled} /></span>
              <span class="admRowMeta">
                {app_name(@app_names, x.app_id)} · {SettingsLabels.provider_label(x.provider)}{if x.repo || x.project_key,
                  do: " · #{x.repo || x.project_key}"}
              </span>
            </div>
          </li>
        </ul>
        <.empty_state :if={@issues == [] and @apps != []} title={dgettext("settings", "No development integration yet")}>
          {dgettext("settings", "For GitHub, the GitHub App under Integrations › GitHub is often enough.")}
        </.empty_state>
        <.no_apps :if={@issues == [] and @apps == []} />
        <details :if={@apps != []} class="admDisclosure admAdd" open={@issues == []}>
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
                hint={dgettext("settings", "Stored encrypted.")}
              >
                <input type="password" name="token" required autocomplete="new-password" />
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
        <ul :if={@telemetry != []} class="admList">
          <li :for={x <- @telemetry} class="admRow" id={"telemetry-#{x.id}"}>
            <div class="admRowMain">
              <span class="admRowTitle">
                {x.name}
                <.status_pill tone={
                  cond do
                    x.last_error -> "bad"
                    x.last_sync_at -> "good"
                    true -> "neutral"
                  end
                }>
                  <%= cond do %>
                    <% x.last_error -> %>
                      {dgettext("settings", "Error")}
                    <% x.last_sync_at -> %>
                      {dgettext("settings", "Synced")}
                    <% true -> %>
                      {dgettext("settings", "Not synced yet")}
                  <% end %>
                </.status_pill>
              </span>
              <span class="admRowMeta">
                {app_name(@app_names, x.app_id)} · {SettingsLabels.provider_label(x.provider)}{if x.last_sync_at,
                  do: " · #{ReviewRelayWeb.Format.relative(x.last_sync_at, @locale)}"}
              </span>
              <details :if={x.last_error} class="admTech">
                <summary>{dgettext("settings", "Show last error")}</summary>
                <pre>{x.last_error}</pre>
              </details>
            </div>
          </li>
        </ul>
        <.empty_state :if={@telemetry == [] and @apps != []} title={dgettext("settings", "No telemetry source yet")}>
          {dgettext("settings", "Crash signals help link reviews to technical errors faster.")}
        </.empty_state>
        <.no_apps :if={@telemetry == [] and @apps == []} />
        <div :if={@ingest_secret} class="notice warn" role="status" id="ingest-secret">
          <strong>{dgettext("settings", "Generic telemetry ingest secret")}</strong>
          <p>{dgettext("settings", "Copy this secret now. ReviewRelay stores only its hash.")}</p>
          <pre>{@ingest_secret.secret}</pre>
          <p>Endpoint: <code>{@ingest_secret.endpoint}</code></p>
          <p>{dgettext("settings", "Send it as")} <code>Authorization: Bearer &lt;secret&gt;</code>.</p>
        </div>
        <details :if={@apps != []} class="admDisclosure admAdd" open={@telemetry == []}>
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
        <ul :if={@status_sources != []} class="admList">
          <li :for={x <- @status_sources} class="admRow" id={"status-#{x.id}"}>
            <div class="admRowMain">
              <span class="admRowTitle">{x.name}<.active_pill enabled={x.enabled} /></span>
              <span class="admRowMeta">{app_name(@app_names, x.app_id)} · {SettingsLabels.provider_label(x.provider)}</span>
            </div>
          </li>
        </ul>
        <.empty_state :if={@status_sources == []} title={dgettext("settings", "No status source yet")}>
          {dgettext("settings", "Without a status source ReviewRelay only detects outages from the reviews themselves.")}
        </.empty_state>
        <details class="admDisclosure admAdd" open={@status_sources == []}>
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
                  <option value="statuspage">Statuspage.io</option>
                  <option value="generic">{dgettext("settings", "Other compatible source")}</option>
                  <option value="apple">Apple</option>
                  <option value="google">Google</option>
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
