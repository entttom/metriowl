defmodule ReviewRelayWeb.IntelligenceLive.Index do
  @moduledoc """
  `/intelligence` – "Probleme & Releases" (port of `src/app/intelligence/page.tsx`) with the tabs incidents, releases,
  signals and status (`?tab=`). Data is limited to the apps the user can access; workspace-wide signals (competitors)
  only for users who see every app. Actions run through `ReviewRelayWeb.IntelligenceLive.Actions`.
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.IntelligenceComponents
  import ReviewRelayWeb.IntelligenceTabs

  alias ReviewRelay.Actor
  alias ReviewRelay.Intelligence.Apps
  alias ReviewRelayWeb.IntelligenceLive.{Actions, IndexData}

  @tabs ~w(incidents releases signals status)

  # Section anchors of the pages merged here → the tab that now holds them (resolved in the browser).
  @legacy_hashes %{
    "incidents" => "/intelligence?tab=incidents",
    "known-issues" => "/intelligence?tab=incidents",
    "incident-analysis" => "/intelligence?tab=incidents#incidents",
    "evidence-packs" => "/intelligence?tab=incidents",
    "release-health" => "/intelligence?tab=releases",
    "early-signals" => "/intelligence?tab=releases",
    "review-changes" => "/intelligence?tab=releases",
    "release-evidence" => "/intelligence?tab=releases",
    "signals" => "/intelligence?tab=signals#expectation-gaps",
    "patterns" => "/intelligence?tab=signals",
    "competitors" => "/intelligence?tab=signals",
    "roadmap" => "/feedback?tab=features",
    "configuration" => "/intelligence/automation#watchlists",
    "service-status" => "/intelligence?tab=status",
    "release-signals" => "/intelligence?tab=status",
    "anomalies" => "/intelligence?tab=status",
    "backups" => "/settings/backups",
    "integrations" => "/settings"
  }

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: dgettext("intelligence", "Issues & releases"),
       tab: "incidents",
       legacy_hashes: Jason.encode!(@legacy_hashes)
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    tab = if params["tab"] in @tabs, do: params["tab"], else: "incidents"
    {:noreply, socket |> assign(:tab, tab) |> load()}
  end

  @impl true
  def handle_event("intel", params, socket) do
    socket =
      case Actions.run(params, socket.assigns.current_actor, socket.assigns.locale) do
        {:ok, message} -> put_flash(socket, :info, message)
        {:error, message} -> put_flash(socket, :error, message)
      end

    {:noreply, load(socket)}
  end

  defp load(socket) do
    actor = socket.assigns.current_actor
    locale = socket.assigns.locale
    app_rows = Apps.list(actor.tenant_id, actor)

    scope = %{
      tenant_id: actor.tenant_id,
      actor: actor,
      locale: locale,
      is_admin: Actor.admin?(actor),
      restricted: actor.app_ids != :all,
      app_rows: app_rows,
      ids: Enum.map(app_rows, & &1.id),
      names: Map.new(app_rows, &{&1.id, &1.name})
    }

    data =
      case socket.assigns.tab do
        "incidents" -> IndexData.incidents(scope)
        "releases" -> IndexData.releases(scope)
        "signals" -> IndexData.signals(scope)
        "status" -> IndexData.status(scope)
      end

    assign(socket,
      scope: scope,
      data: data,
      incident_count: IndexData.active_incident_count(scope),
      status_count: IndexData.status_attention_count(scope)
    )
  end

  defp tab_items(assigns) do
    incident_count = assigns.incident_count
    status_count = assigns.status_count

    [
      %{
        key: "incidents",
        href: tab_href("/intelligence", nil),
        label: dgettext("intelligence", "Incidents"),
        count: incident_count,
        count_label: dgettext("intelligence", "%{count} active", count: incident_count)
      },
      %{key: "releases", href: tab_href("/intelligence", "releases"), label: dgettext("intelligence", "Releases")},
      %{key: "signals", href: tab_href("/intelligence", "signals"), label: dgettext("intelligence", "Signals")},
      Map.merge(
        %{key: "status", href: tab_href("/intelligence", "status"), label: dgettext("intelligence", "Store status")},
        if(status_count > 0,
          do: %{
            count: status_count,
            count_label: dgettext("intelligence", "%{count} need attention", count: status_count)
          },
          else: %{}
        )
      )
    ]
  end

  defp description("incidents"),
    do:
      dgettext(
        "intelligence",
        "Issue clusters from negative reviews with a cause hypothesis and next steps – plus the known issues used in responses."
      )

  defp description("releases"),
    do:
      dgettext(
        "intelligence",
        "How each app version performs compared with its predecessor – from the first reviews to the bundled evidence."
      )

  defp description("signals"),
    do:
      dgettext(
        "intelligence",
        "Early hints from reviews: expectation gaps, sentiment shifts, new phrases, patterns and competitors."
      )

  defp description("status"),
    do: dgettext("intelligence", "Service incidents, rollout signals and unusual review patterns.")

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :tab_items, tab_items(assigns))

    ~H"""
    <Layouts.app
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
    >
      <div class="ixPage" id="intelligence-page" phx-hook="LegacyHashRedirect" data-map={@legacy_hashes}>
        <.page_header title={dgettext("intelligence", "Issues & releases")} description={description(@tab)}>
          <:actions :if={@scope.app_rows != []}>
            <form :if={@tab == "signals" && @scope.is_admin} phx-submit="intel">
              <input type="hidden" name="endpoint" value="advanced" />
              <button class="button secondary sm" name="action" value="run_now">
                {dgettext("intelligence", "Refresh analyses")}
              </button>
            </form>
            <.link
              :if={!(@tab == "signals" && @scope.is_admin)}
              class="button secondary sm"
              navigate="/intelligence/analyst"
            >
              {dgettext("intelligence", "Ask the analyst")}
            </.link>
          </:actions>
        </.page_header>
        <%= if @scope.app_rows == [] do %>
          <.ix_empty
            title={dgettext("intelligence", "No apps available yet")}
            body={
              if @scope.is_admin,
                do:
                  dgettext(
                    "intelligence",
                    "Once apps are connected and reviews imported, ReviewRelay detects issue clusters and release signals here."
                  ),
                else:
                  dgettext(
                    "intelligence",
                    "An administrator first needs to connect a store and share apps with you. ReviewRelay then detects issue clusters and release signals here."
                  )
            }
          >
            <:action :if={@scope.is_admin}>
              <.link class="button" navigate="/onboarding">{dgettext("intelligence", "Open setup")}</.link>
            </:action>
          </.ix_empty>
        <% else %>
          <.tabs items={@tab_items} current={@tab} label={dgettext("intelligence", "Sections")} />
          <.incidents_tab :if={@tab == "incidents"} scope={@scope} data={@data} />
          <.releases_tab :if={@tab == "releases"} scope={@scope} data={@data} />
          <.signals_tab :if={@tab == "signals"} scope={@scope} data={@data} />
          <.status_tab :if={@tab == "status"} scope={@scope} data={@data} />
        <% end %>
      </div>
    </Layouts.app>
    """
  end
end
