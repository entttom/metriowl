defmodule MetriOwlWeb.ProductAnalyticsLive.Dashboard do
  @moduledoc """
  `/usage`: product analytics of the apps the user may access. Tabs (`?tab=`): `overview` (active installations,
  sessions, events, trends, breakdowns), `events` (top events, trend and properties of one event), `features`
  (feature adoption of one app), `retention` (cohorts). Filters live in the URL (`MetriOwl.ProductAnalytics.Filters`);
  every figure comes from the domain modules, which apply the app permissions of the actor.

  Without a selected app and with data of several apps (`Metrics.mixed?/2`, assign `mixed`) the overview compares the
  apps instead of listing version and build numbers, the version filter is off and lists name the app of each row.
  Feature adoption and retention always show one app.
  """
  use MetriOwlWeb, :live_view

  import MetriOwlWeb.ProductAnalyticsComponents
  import MetriOwlWeb.SalesComponents, only: [chart: 1, async_boundary: 1]
  import MetriOwlWeb.InsightsComponents, only: [section_head: 1, kpi_row: 1, ix_empty: 1]

  alias MetriOwl.Actor
  alias MetriOwl.ProductAnalytics.{DashboardLayout, Events, Features, Filters, Live, Metrics, Query, RetentionAnalysis}
  alias MetriOwlWeb.ProductAnalyticsLive.{ErrorsTab, ExportTab, SessionsTab}
  alias MetriOwlWeb.SalesLive.Board

  @tabs ~w(overview events sessions errors features retention live export)
  @one_app_tabs ~w(features retention)
  @live_refresh_ms 10_000

  @impl true
  def mount(_params, _session, socket) do
    actor = socket.assigns.current_actor
    apps = Metrics.apps(actor)

    {:ok,
     assign(socket,
       page_title: dgettext("product_analytics", "Product analytics"),
       apps: Enum.map(apps, & &1.app),
       app_names: Map.new(apps, &{&1.app.id, &1.app.name}),
       app_rows: apps,
       any_data?: Enum.any?(apps, & &1.has_data),
       is_admin: Actor.admin?(actor),
       board_layout: DashboardLayout.get(actor),
       editing: false,
       tab: nil
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    actor = socket.assigns.current_actor
    tab = if params["tab"] in @tabs, do: params["tab"], else: "overview"

    rows = socket.assigns.app_rows
    requested = Filters.parse(params)
    selected = default_app(requested, tab, rows)
    mixed? = Metrics.mixed?(selected, rows)
    filters = Metrics.resolve(actor, if(mixed?, do: %{selected | version: nil}, else: selected))

    reset? = tab != socket.assigns.tab
    session = live_session_param(params)

    {:noreply,
     socket
     |> assign(
       tab: tab,
       filters: filters,
       query: Filters.to_query(filters),
       # The app a tab picked by itself does not stick to the other tabs.
       tabs_query: Filters.to_query(%{filters | app_id: requested.app_id}),
       mixed: mixed?,
       live_session: session,
       tab_params: params,
       dims: Metrics.dimension_values(actor, filters)
     )
     |> load(tab, filters, session, params, reset?)
     |> schedule_live(tab)}
  end

  defp load(socket, tab, filters, session, params, reset?) do
    actor = socket.assigns.current_actor
    params = Map.merge(params, %{"__layout" => socket.assigns.board_layout, "__mixed" => socket.assigns.mixed})
    assign_async(socket, :data, fn -> {:ok, %{data: fetch(tab, actor, filters, session, params)}} end, reset: reset?)
  end

  defp live_session_param(%{"session" => sid, "session_app" => app_id})
       when is_binary(sid) and is_binary(app_id) and byte_size(sid) <= 64 and byte_size(app_id) <= 64,
       do: {app_id, sid}

  defp live_session_param(_params), do: nil

  # The live tab refreshes itself every 10 s while it is open (one timer per LiveView).
  defp schedule_live(socket, "live") do
    if connected?(socket) and !socket.assigns[:live_timer],
      do: assign(socket, live_timer: Process.send_after(self(), :live_tick, @live_refresh_ms)),
      else: socket
  end

  defp schedule_live(socket, _tab), do: socket

  @impl true
  def handle_info(:live_tick, socket) do
    socket = assign(socket, live_timer: nil)

    if socket.assigns.tab == "live" do
      actor = socket.assigns.current_actor
      filters = socket.assigns.filters
      session = socket.assigns.live_session

      {:noreply,
       socket
       |> assign_async(:data, fn -> {:ok, %{data: fetch("live", actor, filters, session, %{})}} end, reset: false)
       |> schedule_live("live")}
    else
      {:noreply, socket}
    end
  end

  # Feature adoption and retention need one app: the selected one, else the first app with data, else the first app.
  defp default_app(%{app_id: nil} = filters, tab, rows) when tab in @one_app_tabs do
    case Enum.find(rows, & &1.has_data) || List.first(rows) do
      nil -> filters
      row -> %{filters | app_id: row.app.id}
    end
  end

  defp default_app(filters, _tab, _rows), do: filters

  defp fetch("live", actor, filters, session, _params) do
    %{
      live: Live.snapshot(actor, filters),
      session: session && Live.session(actor, elem(session, 0), elem(session, 1))
    }
  end

  defp fetch("errors", actor, filters, _session, params), do: ErrorsTab.fetch(actor, filters, params)
  defp fetch("sessions", actor, filters, session, params), do: SessionsTab.fetch(actor, filters, session, params)

  defp fetch("overview", actor, filters, _session, params) do
    layout = params["__layout"] || DashboardLayout.default()
    mixed? = params["__mixed"] == true
    shown = layout |> DashboardLayout.visible(DashboardLayout.available(mixed?)) |> Enum.map(& &1.id)

    breakdowns =
      for {id, dim} <- [
            {"versions", :app_version},
            {"builds", :app_build},
            {"os", :os_version},
            {"platforms", :platform},
            {"devices", :device_model},
            {"countries", :country_code},
            {"regions", :region_name},
            {"browsers", :engine_name}
          ],
          id in shown,
          into: %{},
          do: {id, Metrics.breakdown(actor, filters, dim)}

    events = DashboardLayout.events(layout)

    %{
      mixed: mixed?,
      apps: if("apps" in shown, do: Metrics.by_app(actor, filters), else: []),
      overview: Metrics.overview(actor, filters),
      series: Metrics.series(actor, filters),
      breakdowns: breakdowns,
      compare: if("compare" in shown and events != [], do: Events.compare(actor, filters, events))
    }
  end

  defp fetch("export", actor, filters, _session, _params), do: ExportTab.fetch(actor, filters)
  defp fetch(tab, actor, filters, _session, _params), do: fetch(tab, actor, filters)

  defp fetch("events", actor, filters) do
    %{
      overview: Metrics.overview(actor, filters),
      top: Events.top(actor, filters),
      series: if(filters.event, do: Events.series_buckets(actor, filters), else: []),
      properties: if(filters.event, do: Events.properties(actor, filters), else: []),
      numeric: if(filters.event, do: Events.numeric_properties(actor, filters), else: [])
    }
  end

  defp fetch("features", actor, filters) do
    %{
      overview: Metrics.overview(actor, filters),
      adoption: filters.app_id && Features.adoption(actor, filters),
      versions: if(filters.app_id, do: Features.by_version(actor, filters), else: []),
      trend: if(filters.app_id, do: Features.trend(actor, filters), else: [])
    }
  end

  defp fetch("retention", actor, filters) do
    %{overview: Metrics.overview(actor, filters), retention: RetentionAnalysis.cohorts(actor, filters)}
  end

  @impl true
  def handle_event("filter", params, socket) do
    f = socket.assigns.filters
    custom? = params["from"] != Date.to_iso8601(f.from) or params["to"] != Date.to_iso8601(f.to)

    query =
      socket.assigns.query
      |> Map.merge(
        Map.take(params, ~w(app platform version os event prop_key prop_value event_name device country browser g))
      )
      |> Map.put("debug", if(params["debug"] in ["1", "only"], do: params["debug"]))
      |> then(fn q ->
        if custom?,
          do: Map.merge(q, %{"range" => "custom", "from" => params["from"], "to" => params["to"]}),
          else: q
      end)

    {:noreply, push_patch(socket, to: href("/usage", query, tab_param(socket.assigns.tab)))}
  end

  def handle_event("error_filter", params, socket) do
    query =
      socket.assigns.query
      |> Map.merge(Map.take(params, ~w(etype severity kind)))
      |> Map.put("tab", "errors")

    {:noreply, push_patch(socket, to: href("/usage", query))}
  end

  # ------------------------------------------------------------------------------------------------ layout

  def handle_event("customize", _params, socket), do: {:noreply, assign(socket, editing: !socket.assigns.editing)}

  def handle_event("block_toggle", %{"id" => id}, socket),
    do: change_layout(socket, &DashboardLayout.update(&1, id, fn b -> %{b | collapsed: !b.collapsed} end))

  def handle_event("block_move", %{"id" => id, "dir" => dir}, socket),
    do: change_layout(socket, &DashboardLayout.move(&1, id, dir, DashboardLayout.available(socket.assigns.mixed)))

  def handle_event("block_order", %{"ids" => ids}, socket) when is_list(ids),
    do: change_layout(socket, &DashboardLayout.reorder(&1, ids))

  def handle_event("block_width", %{"id" => id, "width" => width}, socket) when width in ["full", "half"],
    do: change_layout(socket, &DashboardLayout.update(&1, id, fn b -> %{b | width: width} end))

  def handle_event("block_hide", %{"id" => id}, socket),
    do: change_layout(socket, &DashboardLayout.update(&1, id, fn b -> %{b | hidden: true} end), true)

  def handle_event("block_show", %{"id" => id}, socket),
    do: change_layout(socket, &DashboardLayout.update(&1, id, fn b -> %{b | hidden: false, collapsed: false} end), true)

  def handle_event("layout_reset", _params, socket),
    do: change_layout(socket, fn _ -> DashboardLayout.default() end, true)

  def handle_event("compare_events", %{"events" => events}, socket) when is_map(events) do
    names =
      events
      |> Enum.flat_map(fn {i, v} ->
        case {Integer.parse(to_string(i)), v} do
          {{n, ""}, v} when is_binary(v) -> [{n, String.trim(v)}]
          _ -> []
        end
      end)
      |> Enum.sort()
      |> Enum.map(&elem(&1, 1))
      |> Enum.reject(&(&1 == ""))

    if names == DashboardLayout.events(socket.assigns.board_layout),
      do: {:noreply, socket},
      else: change_layout(socket, &DashboardLayout.put_events(&1, names), true)
  end

  def handle_event("compare_events", _params, socket), do: {:noreply, socket}

  defp change_layout(socket, fun, reload? \\ false) do
    layout = DashboardLayout.save(socket.assigns.current_actor, fun.(socket.assigns.board_layout))
    socket = assign(socket, board_layout: layout)

    if reload? and socket.assigns.tab == "overview" do
      a = socket.assigns
      {:noreply, load(socket, "overview", a.filters, a.live_session, a.tab_params, false)}
    else
      {:noreply, socket}
    end
  end

  # Version numbers of several apps have nothing in common: the filter needs an app.
  defp filter_fields(tab, true), do: filter_fields(tab, false) -- [:version]
  defp filter_fields(tab, false), do: filter_fields(tab)

  # Tabs built on installations or the live window do not apply the dashboard-wide raw-event filters.
  defp filter_fields(tab) when tab in ~w(features retention live),
    do: [:range, :app, :platform, :version, :os, :debug]

  defp filter_fields("errors"), do: [:range, :app, :platform, :version, :os, :country, :debug]
  defp filter_fields("export"), do: [:app]

  defp filter_fields(_tab),
    do: [:range, :granularity, :app, :platform, :version, :os, :event_name, :device, :country, :browser, :debug]

  defp one_app_tabs, do: @one_app_tabs

  defp tab_param("overview"), do: %{}
  defp tab_param(tab), do: %{"tab" => tab}

  defp tab_items(assigns) do
    query = Map.drop(assigns.tabs_query, ["event", "prop_key", "prop_value"])

    for {key, label} <- [
          {"overview", dgettext("product_analytics", "Overview")},
          {"events", dgettext("product_analytics", "Events")},
          {"sessions", dgettext("product_analytics", "Sessions")},
          {"errors", dgettext("product_analytics", "Errors")},
          {"features", dgettext("product_analytics", "Feature adoption")},
          {"retention", dgettext("product_analytics", "Retention")},
          {"live", dgettext("product_analytics", "Live")},
          {"export", dgettext("product_analytics", "Export")}
        ] do
      %{key: key, label: label, href: href("/usage", query, tab_param(key))}
    end
  end

  defp export_kinds("overview", true), do: ~w(daily os)
  defp export_kinds(tab, _mixed?), do: export_kinds(tab)

  defp export_kinds("overview"), do: ~w(daily versions builds os)
  defp export_kinds("events"), do: ~w(events)
  defp export_kinds("features"), do: ~w(features)
  defp export_kinds("retention"), do: ~w(retention)
  defp export_kinds("live"), do: ~w(events)
  defp export_kinds("sessions"), do: ~w(events)
  defp export_kinds("errors"), do: ~w(errors)
  defp export_kinds("export"), do: ~w(daily events countries)

  @impl true
  def render(assigns) do
    assigns = assign(assigns, tabs: tab_items(assigns))

    ~H"""
    <Layouts.app
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
    >
      <div class="ixPage sxPage paPage">
        <.page_header
          title={dgettext("product_analytics", "Product analytics")}
          description={
            dgettext(
              "product_analytics",
              "How your apps are actually used: active installations, sessions, events and feature adoption, received from the MetriOwl SDK (or the Aptabase SDKs). UTC days."
            )
          }
        >
          <:actions>
            <.export_menu query={Map.merge(@query, tab_param(@tab))} kinds={export_kinds(@tab, @mixed)} raw={@is_admin} />
            <.link
              :if={@filters.app_id}
              navigate={"/usage/apps/#{@filters.app_id}"}
              class="button ghost sm"
            >{dgettext("product_analytics", "App overview")}</.link>
            <.link navigate="/usage/setup" class="button ghost sm">{dgettext("product_analytics", "Add the SDK")}</.link>
            <.link :if={@is_admin} navigate="/settings/usage" class="button ghost sm">
              {dgettext("product_analytics", "Keys & settings")}
            </.link>
          </:actions>
        </.page_header>

        <.no_data :if={!@any_data?} is_admin={@is_admin} />

        <.filter_bar
          filters={@filters}
          path="/usage"
          apps={@apps}
          dims={@dims}
          require_app={@tab in one_app_tabs()}
          query_extra={tab_param(@tab)}
          fields={filter_fields(@tab, @mixed)}
        />
        <.tabs items={@tabs} current={@tab} label={dgettext("product_analytics", "Sections")} />

        <.async_boundary :let={data} result={@data}>
          <.tab
            tab={@tab}
            data={data}
            filters={@filters}
            query={@query}
            locale={@locale}
            is_admin={@is_admin}
            board_layout={@board_layout}
            editing={@editing}
            dims={@dims}
            app_names={@app_names}
            show_app={@mixed}
          />
        </.async_boundary>
      </div>
    </Layouts.app>
    """
  end

  attr :tab, :string, required: true
  attr :data, :map, required: true
  attr :filters, :map, required: true
  attr :query, :map, required: true
  attr :locale, :string, required: true
  attr :is_admin, :boolean, default: false
  attr :board_layout, :list, default: []
  attr :editing, :boolean, default: false
  attr :dims, :map, default: %{}
  attr :app_names, :map, default: %{}
  attr :show_app, :boolean, default: false, doc: "lists name the app of each row"

  defp tab(%{tab: "errors", data: %{groups: groups}} = assigns) when not is_nil(groups) do
    ~H"""
    <ErrorsTab.render
      data={@data}
      filters={@filters}
      query={@query}
      locale={@locale}
      app_names={@app_names}
      show_app={@show_app}
    />
    """
  end

  defp tab(%{tab: "sessions", data: %{sessions: sessions}} = assigns) when not is_nil(sessions) do
    ~H"""
    <SessionsTab.render
      data={@data}
      filters={@filters}
      query={@query}
      locale={@locale}
      app_names={@app_names}
      show_app={@show_app}
    />
    """
  end

  defp tab(%{tab: "export", data: %{months: months}} = assigns) when not is_nil(months) do
    ~H"""
    <ExportTab.render data={@data} filters={@filters} query={@query} locale={@locale} is_admin={@is_admin} />
    """
  end

  defp tab(%{data: %{overview: nil}} = assigns) do
    ~H"""
    <.ix_empty title={dgettext("product_analytics", "No access to this app")} />
    """
  end

  defp tab(%{tab: "overview"} = assigns) do
    available = DashboardLayout.available(assigns.data.mixed)
    visible = DashboardLayout.visible(assigns.board_layout, available)

    assigns =
      assign(assigns,
        ov: assigns.data.overview,
        available: available,
        visible: visible,
        first_id: visible |> List.first(%{id: nil}) |> Map.get(:id),
        last_id: visible |> List.last(%{id: nil}) |> Map.get(:id)
      )

    ~H"""
    <.data_notes overview={@ov} locale={@locale} />
    <div class="paBoardBar">
      <button type="button" class="button ghost sm" phx-click="customize" aria-pressed={to_string(@editing)}>
        <.icon name="dashboard" />
        {if @editing, do: dgettext("product_analytics", "Done"), else: dgettext("product_analytics", "Customise")}
      </button>
    </div>
    <Board.customize_panel
      :if={@editing}
      layout={@board_layout}
      available={@available}
      titles={&block_title/1}
      id="usage-customize"
      can_add_chart={false}
      limited={false}
    />
    <div
      class={["sxBoard", @editing && "sxBoardEditing"]}
      id="usage-board"
      phx-hook="SalesBoard"
      data-editing={to_string(@editing)}
    >
      <Board.block
        :for={block <- @visible}
        block={block}
        editing={@editing}
        first={block.id == @first_id}
        last={block.id == @last_id}
        titles={&block_title/1}
        id_prefix="usage-block"
      >
        <.overview_block
          block={block}
          data={@data}
          ov={@ov}
          filters={@filters}
          query={@query}
          locale={@locale}
          dims={@dims}
          app_names={@app_names}
        />
      </Board.block>
    </div>
    <p class="sxFootnote">
      {dgettext(
        "product_analytics",
        "Share = installations with the value ÷ all active installations of the period. An installation that updated during the period counts for each of its versions, so the shares can add up to more than 100 %."
      )}
    </p>

    <.definitions terms={[
      :users,
      :median_duration,
      :active_installations,
      :new_installations,
      :returning_installations,
      :sessions,
      :events_per_session,
      :coverage,
      :dau
    ]} />
    """
  end

  defp tab(%{tab: "events"} = assigns) do
    ~H"""
    <.data_notes overview={@data.overview} locale={@locale} />
    <section class="sxSection" aria-labelledby="usage-events-title">
      <.section_head
        id="usage-events-title"
        title={dgettext("product_analytics", "Most frequent events")}
        description={
          if @filters.prop_key,
            do:
              dgettext("product_analytics", "Only events with %{key} = %{value}.",
                key: @filters.prop_key,
                value: @filters.prop_value || ""
              ),
            else: dgettext("product_analytics", "Change compared with the previous period of the same length.")
        }
      >
        <:actions>
          <.link
            :if={@filters.prop_key}
            patch={href("/usage", Map.drop(@query, ["prop_key", "prop_value"]), %{"tab" => "events"})}
            class="button ghost sm"
          >
            {dgettext("product_analytics", "Remove property filter")}
          </.link>
        </:actions>
      </.section_head>
      <.ix_empty :if={@data.top == []} compact title={dgettext("product_analytics", "No events in this period")} />
      <div :if={@data.top != []} class="sxCard flush">
        <div class="tableWrap sxTableWrap">
          <table class="compact">
            <caption class="srOnly">{dgettext("product_analytics", "Events")}</caption>
            <thead>
              <tr>
                <th scope="col">{dgettext("product_analytics", "Event")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Count")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Change")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Sessions")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Installations")}</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={row <- @data.top} class={row.name == @filters.event && "paSelected"}>
                <th scope="row">
                  <.link
                    patch={
                      href("/usage", Map.drop(@query, ["prop_key", "prop_value"]), %{"tab" => "events", "event" => row.name})
                    }
                    class="paMono"
                  >
                    {row.name}
                  </.link>
                </th>
                <td class="num">{count(row.events, @locale)}</td>
                <td class="num">{signed(row.change, @locale) || dash()}</td>
                <td class="num">{count(row.sessions, @locale)}</td>
                <td class="num">{count(row.installations, @locale)}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
    </section>

    <section :if={@filters.event} class="sxSection" aria-labelledby="usage-event-title">
      <.section_head
        id="usage-event-title"
        title={@filters.event}
        description={dgettext("product_analytics", "UTC time.")}
      />
      <div class="sxCard">
        <.chart
          id="usage-event-series"
          title={dgettext("product_analytics", "Events over time")}
          buckets={@data.series}
          granularity={@filters.granularity}
          locale={@locale}
          incomplete_label={today_label()}
          series={[
            %{
              key: "events",
              label: dgettext("product_analytics", "Events"),
              color: 2,
              format: :int,
              values: Enum.map(@data.series, & &1.events)
            },
            %{
              key: "installations",
              label: dgettext("product_analytics", "Installations"),
              color: 1,
              format: :int,
              values: Enum.map(@data.series, & &1.installations)
            }
          ]}
        />
      </div>
      <div class="sxCard flush">
        <h3>{dgettext("product_analytics", "Property values")}</h3>
        <p :if={@data.properties == []} class="sxChartEmpty">
          {dgettext("product_analytics", "This event has no properties in the period.")}
        </p>
        <div :if={@data.properties != []} class="tableWrap sxTableWrap">
          <table class="compact">
            <caption class="srOnly">{dgettext("product_analytics", "Property values")}</caption>
            <thead>
              <tr>
                <th scope="col">{dgettext("product_analytics", "Property")}</th>
                <th scope="col">{dgettext("product_analytics", "Value")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Events")}</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={p <- @data.properties}>
                <th scope="row" class="paMono">{p.key}</th>
                <td>
                  <.link patch={href("/usage", @query, %{"tab" => "events", "prop_key" => p.key, "prop_value" => p.value})}>
                    {p.value}
                  </.link>
                </td>
                <td class="num">{count(p.events, @locale)}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
      <div :if={@data.numeric != []} class="sxCard flush">
        <h3>{dgettext("product_analytics", "Numeric properties")}</h3>
        <div class="tableWrap sxTableWrap">
          <table class="compact">
            <caption class="srOnly">{dgettext("product_analytics", "Numeric properties")}</caption>
            <thead>
              <tr>
                <th scope="col">{dgettext("product_analytics", "Property")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Values")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Sum")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Average")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Median")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Minimum")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Maximum")}</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={n <- @data.numeric}>
                <th scope="row" class="paMono">{n.key}</th>
                <td class="num">{count(n.count, @locale)}</td>
                <td class="num">{decimal(n.sum, @locale)}</td>
                <td class="num">{decimal(n.avg, @locale)}</td>
                <td class="num">{decimal(n.median, @locale)}</td>
                <td class="num">{decimal(n.min, @locale)}</td>
                <td class="num">{decimal(n.max, @locale)}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
    </section>
    <.definitions terms={[:events, :sessions, :active_installations, :numeric_properties]} />
    """
  end

  defp tab(%{tab: "features", data: %{adoption: nil}} = assigns) do
    ~H"""
    <.ix_empty
      title={dgettext("product_analytics", "Choose an app")}
      body={dgettext("product_analytics", "Feature adoption is shown for one app at a time.")}
    />
    """
  end

  defp tab(%{tab: "features"} = assigns) do
    adoption = assigns.data.adoption
    trend = assigns.data.trend
    days = trend |> Enum.map(& &1.date) |> Enum.uniq() |> Enum.sort(Date)
    by_day = Enum.group_by(trend, & &1.key)

    assigns =
      assign(assigns,
        adoption: adoption,
        totals: adoption.totals,
        trend_buckets: day_buckets(Enum.map(days, &%{date: &1})),
        trend_series:
          adoption.features
          |> Enum.take(8)
          |> Enum.with_index(1)
          |> Enum.map(fn {feature, i} ->
            values = Map.new(Map.get(by_day, feature.key, []), &{&1.date, &1.share})

            %{
              key: feature.key,
              label: feature.label,
              color: i,
              format: :rate,
              values: Enum.map(days, &Map.get(values, &1))
            }
          end)
      )

    ~H"""
    <.kpi_row label={dgettext("product_analytics", "Feature state coverage")}>
      <.tile
        id="kpi-fa-active"
        label={dgettext("product_analytics", "Active installations")}
        value={count(@totals.active, @locale)}
        term={:active_installations}
        locale={@locale}
      />
      <.tile
        id="kpi-fa-coverage"
        label={dgettext("product_analytics", "Active with a valid feature state")}
        value={share(@totals.state_coverage, @locale)}
        locale={@locale}
      >
        <:foot>{count(@totals.active_with_state, @locale)}</:foot>
      </.tile>
      <.tile
        id="kpi-fa-known"
        label={dgettext("product_analytics", "Known installations with a valid state")}
        value={count(@totals.known_fresh, @locale)}
        locale={@locale}
      >
        <:foot>{dgettext("product_analytics", "Validity: %{days} days", days: @adoption.max_age_days)}</:foot>
      </.tile>
    </.kpi_row>

    <section class="sxSection" aria-labelledby="usage-features-title">
      <.section_head
        id="usage-features-title"
        title={dgettext("product_analytics", "Features")}
        description={
          dgettext(
            "product_analytics",
            "Activation from the last known feature_state per installation (as of now); usage from the events of the selected range."
          )
        }
      >
        <:actions>
          <.link :if={@is_admin} navigate="/settings/usage#usage-features" class="button ghost sm">{dgettext(
            "product_analytics",
            "Define features"
          )}</.link>
        </:actions>
      </.section_head>
      <.ix_empty
        :if={@adoption.features == []}
        compact
        title={dgettext("product_analytics", "No features defined for this app")}
        body={
          dgettext(
            "product_analytics",
            "Define the features of the app and send a feature_state event with their current state."
          )
        }
      />
      <div :if={@adoption.features != []} class="sxCard flush">
        <div class="tableWrap sxTableWrap">
          <table class="compact">
            <caption class="srOnly">{dgettext("product_analytics", "Feature adoption")}</caption>
            <thead>
              <tr>
                <th scope="col">{dgettext("product_analytics", "Feature")}</th>
                <th scope="col" class="num">
                  {dgettext("product_analytics", "Enabled")}<.definition term={:feature_enabled} id="th-enabled" />
                </th>
                <th scope="col" class="num">{dgettext("product_analytics", "With valid state")}</th>
                <th scope="col">
                  {dgettext("product_analytics", "Share")}<.definition term={:feature_share} id="th-share" />
                </th>
                <th scope="col">
                  {dgettext("product_analytics", "Share of active installations")}<.definition
                    term={:feature_share_active}
                    id="th-share-active"
                  />
                </th>
                <th scope="col" class="num">{dgettext("product_analytics", "Stale states")}</th>
                <th scope="col" class="num">
                  {dgettext("product_analytics", "Usage events")}<.definition term={:feature_usage} id="th-usage" />
                </th>
                <th scope="col" class="num">{dgettext("product_analytics", "Using installations")}</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={f <- @adoption.features}>
                <th scope="row">
                  <span class="paFeature">{f.label}<small class="paMono">{f.key}</small></span>
                </th>
                <td class="num">{count(f.enabled, @locale)}</td>
                <td class="num">{count(f.reporting, @locale)}</td>
                <td><.share_cell value={f.share_reporting} label={f.label} locale={@locale} /></td>
                <td><.share_cell value={f.share_active} label={f.label} locale={@locale} /></td>
                <td class="num">{count(f.stale, @locale)}</td>
                <td class="num">{if f.usage_events == [], do: dash(), else: count(f.usage_count, @locale)}</td>
                <td class="num">{if f.usage_events == [], do: dash(), else: count(f.usage_installations, @locale)}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
      <p :if={@adoption.discovered != []} class="paNote" role="note">
        {dgettext("product_analytics", "Reported but not defined yet:")}
        <span :for={d <- @adoption.discovered} class="paChip paMono">{d.key} · {share(d.share_reporting, @locale)}</span>
      </p>
    </section>

    <section :if={@adoption.features != []} class="sxSection" aria-labelledby="usage-feature-trend-head">
      <.section_head
        id="usage-feature-trend-head"
        title={dgettext("product_analytics", "Activation over time")}
        description={
          dgettext(
            "product_analytics",
            "Daily snapshot of the share of installations with a valid state that have the feature enabled."
          )
        }
      />
      <div class="sxCard">
        <.chart
          id="usage-feature-trend"
          title={dgettext("product_analytics", "Share enabled")}
          buckets={@trend_buckets}
          series={@trend_series}
          locale={@locale}
          incomplete_label={today_label()}
          y_min={0}
          y_max={1}
        />
      </div>
    </section>

    <section
      :if={@data.versions != [] and @adoption.features != []}
      class="sxSection"
      aria-labelledby="usage-feature-versions-title"
    >
      <.section_head
        id="usage-feature-versions-title"
        title={dgettext("product_analytics", "By app version")}
        description={
          dgettext("product_analytics", "Current version of the installation; only installations with a valid state.")
        }
      />
      <div class="sxCard flush">
        <div class="tableWrap sxTableWrap">
          <table class="compact">
            <caption class="srOnly">{dgettext("product_analytics", "Feature adoption by app version")}</caption>
            <thead>
              <tr>
                <th scope="col">{dgettext("product_analytics", "Version")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Installations")}</th>
                <th :for={f <- @adoption.features} scope="col">{f.label}</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={v <- @data.versions}>
                <th scope="row" class="paMono">{value_label(v.version)}</th>
                <td class="num">{count(v.installations, @locale)}</td>
                <td :for={f <- @adoption.features}>{share(get_in(v.features, [f.key, :share]), @locale)}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
    </section>
    <.definitions terms={[:feature_enabled, :feature_share, :feature_share_active, :feature_usage]} />
    """
  end

  defp tab(%{tab: "live", data: %{live: nil}} = assigns) do
    ~H"""
    <.ix_empty title={dgettext("product_analytics", "No access to this app")} />
    """
  end

  defp tab(%{tab: "live"} = assigns) do
    live = assigns.data.live

    assigns =
      assign(assigns,
        live: live,
        minute_buckets:
          Enum.map(live.per_minute, &%{date: &1.minute, period_end: &1.minute, complete: true, partial: false})
      )

    ~H"""
    <p class="paNote" role="status">
      <.icon name="activity" size={14} />
      {dgettext(
        "product_analytics",
        "Last %{minutes} minutes by server receive time, refreshed every 10 seconds. The Swift SDK sends in batches every 60 seconds (2 seconds in debug builds).",
        minutes: @live.window_minutes
      )}
    </p>
    <.kpi_row label={dgettext("product_analytics", "Live")}>
      <.tile
        id="live-active"
        label={dgettext("product_analytics", "Sessions active in the last 5 minutes")}
        value={count(@live.active_sessions, @locale)}
        locale={@locale}
      />
      <.tile
        id="live-users"
        label={dgettext("product_analytics", "Users active in the last 5 minutes")}
        value={count(@live.active_users, @locale)}
        term={:users}
        locale={@locale}
      />
      <.tile
        id="live-sessions"
        label={dgettext("product_analytics", "Sessions (30 minutes)")}
        value={count(@live.sessions, @locale)}
        term={:sessions}
        locale={@locale}
      />
      <.tile
        id="live-events"
        label={dgettext("product_analytics", "Events (30 minutes)")}
        value={count(@live.events, @locale)}
        locale={@locale}
      />
    </.kpi_row>
    <div class="sxCard">
      <.chart
        id="usage-live-minutes"
        kind={:bars}
        granularity={:minute}
        height={120}
        title={dgettext("product_analytics", "Events per minute")}
        buckets={@minute_buckets}
        locale={@locale}
        series={[
          %{
            key: "events",
            label: dgettext("product_analytics", "Events"),
            color: 2,
            format: :int,
            values: Enum.map(@live.per_minute, & &1.events)
          }
        ]}
      />
    </div>

    <section :if={@live.geo != []} class="sxSection" aria-labelledby="usage-live-map-head">
      <.section_head
        id="usage-live-map-head"
        title={dgettext("product_analytics", "Where users are active")}
        description={dgettext("product_analytics", "Active users of the last hour by country and region (GeoIP).")}
        level={3}
      />
      <div class="sxCard paMapWrap">
        <div>
          <.world_map id="usage-live-map" points={@live.geo} locale={@locale} />
          <p class="paAttribution">IP Geolocation by DB-IP · Natural Earth</p>
        </div>
        <div class="tableWrap sxTableWrap">
          <table class="compact">
            <caption class="srOnly">{dgettext("product_analytics", "Active users by region")}</caption>
            <thead>
              <tr>
                <th scope="col">{dgettext("product_analytics", "Country")}</th>
                <th scope="col">{dgettext("product_analytics", "Region")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Users")}</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={g <- Enum.take(@live.geo, 15)}>
                <th scope="row">{country_name(g.country)}</th>
                <td>{value_label(g.region)}</td>
                <td class="num">{count(g.users, @locale)}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
    </section>

    <section :if={@data.session} class="sxSection" aria-labelledby="usage-live-session-head">
      <.section_head
        id="usage-live-session-head"
        title={dgettext("product_analytics", "Session …%{id}", id: @data.session.session.session)}
        description={
          dgettext("product_analytics", "%{platform}, version %{version}, %{events} events, %{duration} s",
            platform: platform_name(@data.session.session.platform),
            version: value_label(@data.session.session.app_version),
            events: @data.session.session.event_count,
            duration: @data.session.session.duration_s
          )
        }
      >
        <:actions>
          <.link patch={href("/usage", @query, %{"tab" => "live"})} class="button ghost sm">{dgettext(
            "product_analytics",
            "Close"
          )}</.link>
        </:actions>
      </.section_head>
      <div class="sxCard flush">
        <div class="tableWrap sxTableWrap">
          <table class="compact">
            <caption class="srOnly">{dgettext("product_analytics", "Events of the session")}</caption>
            <thead>
              <tr>
                <th scope="col">{dgettext("product_analytics", "Time (UTC)")}</th>
                <th scope="col">{dgettext("product_analytics", "Event")}</th>
                <th scope="col">{dgettext("product_analytics", "Properties")}</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={e <- @data.session.events}>
                <td class="paMono">{clock(e.event_at)}</td>
                <th scope="row" class="paMono">{e.name}</th>
                <td class="paMono paProps">{props_text(e.props)}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
    </section>

    <div class="sxGrid2">
      <section class="sxSection" aria-labelledby="usage-live-sessions-head">
        <.section_head id="usage-live-sessions-head" title={dgettext("product_analytics", "Recent sessions")} level={3} />
        <p :if={@live.recent_sessions == []} class="sxChartEmpty">
          {dgettext("product_analytics", "No sessions in the last 30 minutes.")}
        </p>
        <div :if={@live.recent_sessions != []} class="sxCard flush">
          <div class="tableWrap sxTableWrap">
            <table class="compact">
              <caption class="srOnly">{dgettext("product_analytics", "Recent sessions")}</caption>
              <thead>
                <tr>
                  <th scope="col">{dgettext("product_analytics", "Session")}</th>
                  <th :if={@show_app} scope="col">{dgettext("product_analytics", "App")}</th>
                  <th scope="col">{dgettext("product_analytics", "Platform")}</th>
                  <th scope="col">{dgettext("product_analytics", "Version")}</th>
                  <th scope="col" class="num">{dgettext("product_analytics", "Events")}</th>
                  <th scope="col">{dgettext("product_analytics", "Last event (UTC)")}</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={s <- @live.recent_sessions}>
                  <th scope="row">
                    <.link
                      patch={
                        href("/usage", @query, %{"tab" => "live", "session" => s.session_id, "session_app" => s.app_id})
                      }
                      class="paMono paNowrap"
                    >…{s.session}</.link>
                    <small :if={s.is_debug} class="muted">debug</small>
                  </th>
                  <td :if={@show_app}>{app_name(@app_names, s.app_id)}</td>
                  <td>{platform_name(s.platform)}</td>
                  <td>{value_label(s.app_version)}</td>
                  <td class="num">{count(s.event_count, @locale)}</td>
                  <td class="paMono">{clock(s.last_event_at)}</td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>
      </section>
      <section class="sxSection" aria-labelledby="usage-live-events-head">
        <.section_head id="usage-live-events-head" title={dgettext("product_analytics", "Recent events")} level={3} />
        <p :if={@live.recent_events == []} class="sxChartEmpty">
          {dgettext("product_analytics", "No events in the last 30 minutes.")}
        </p>
        <div :if={@live.recent_events != []} class="sxCard flush">
          <div class="tableWrap sxTableWrap">
            <table class="compact">
              <caption class="srOnly">{dgettext("product_analytics", "Recent events")}</caption>
              <thead>
                <tr>
                  <th scope="col">{dgettext("product_analytics", "Received (UTC)")}</th>
                  <th scope="col">{dgettext("product_analytics", "Event")}</th>
                  <th :if={@show_app} scope="col">{dgettext("product_analytics", "App")}</th>
                  <th scope="col">{dgettext("product_analytics", "Session")}</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={e <- @live.recent_events}>
                  <td class="paMono">{clock(e.received_at)}</td>
                  <th scope="row" class="paMono">{e.name}</th>
                  <td :if={@show_app}>{app_name(@app_names, e.app_id)}</td>
                  <td>
                    <.link
                      patch={
                        href("/usage", @query, %{"tab" => "live", "session" => e.session_id, "session_app" => e.app_id})
                      }
                      class="paMono paNowrap"
                    >
                      …{e.session}
                    </.link>
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>
      </section>
    </div>
    """
  end

  defp tab(%{tab: "retention", data: %{retention: nil}} = assigns) do
    ~H"""
    <.ix_empty title={dgettext("product_analytics", "No access to this app")} />
    """
  end

  defp tab(%{tab: "retention"} = assigns) do
    assigns = assign(assigns, r: assigns.data.retention)

    ~H"""
    <.data_notes overview={@data.overview} locale={@locale} />
    <.ix_empty
      :if={@r.cohorts == []}
      title={dgettext("product_analytics", "No cohorts in this period")}
      body={dgettext("product_analytics", "Retention needs installation ids (props.installation_id).")}
    />
    <.kpi_row :if={@r.cohorts != []} label={dgettext("product_analytics", "Retention")}>
      <.tile
        :for={
          {key, label} <- [
            d1: dgettext("product_analytics", "Day 1"),
            d7: dgettext("product_analytics", "Day 7"),
            d30: dgettext("product_analytics", "Day 30")
          ]
        }
        id={"kpi-ret-#{key}"}
        label={label}
        value={share(@r.summary[key].rate, @locale)}
        term={:retention}
        locale={@locale}
      >
        <:foot>
          {dgettext("product_analytics", "%{returned} of %{size} installations",
            returned: count(@r.summary[key].returned, @locale),
            size: count(@r.summary[key].cohort_size, @locale)
          )}
        </:foot>
      </.tile>
    </.kpi_row>
    <section :if={@r.cohorts != []} class="sxSection" aria-labelledby="usage-cohorts-title">
      <.section_head
        id="usage-cohorts-title"
        title={dgettext("product_analytics", "Cohorts")}
        description={
          dgettext(
            "product_analytics",
            "Installations first seen on a UTC day. — = day not over yet. Small cohorts (fewer than 5) are marked and fluctuate strongly."
          )
        }
      />
      <div class="sxCard flush">
        <div class="tableWrap sxTableWrap">
          <table class="compact">
            <caption class="srOnly">{dgettext("product_analytics", "Cohorts")}</caption>
            <thead>
              <tr>
                <th scope="col">{dgettext("product_analytics", "First seen")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Installations")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Day 1")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Day 7")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Day 30")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Returned at all")}</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={c <- Enum.reverse(@r.cohorts)} class={c.small && "paSmall"}>
                <th scope="row">
                  {day(c.day, @locale)}
                  <small :if={c.small} class="muted">{dgettext("product_analytics", "small")}</small>
                </th>
                <td class="num">{count(c.size, @locale)}</td>
                <td class="num">{cohort_share(c.d1, c.size, @locale)}</td>
                <td class="num">{cohort_share(c.d7, c.size, @locale)}</td>
                <td class="num">{cohort_share(c.d30, c.size, @locale)}</td>
                <td class="num">{cohort_share(c.returned, c.size, @locale)}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
    </section>
    <.definitions terms={[:retention, :new_installations]} />
    """
  end

  @doc false
  def block_title("kpis"), do: dgettext("product_analytics", "Key figures")
  def block_title("windows"), do: dgettext("product_analytics", "Active installations by window")
  def block_title("trend"), do: dgettext("product_analytics", "Users and installations over time")
  def block_title("compare"), do: dgettext("product_analytics", "Compare events")
  def block_title("activity"), do: dgettext("product_analytics", "Sessions, events and new installations")
  def block_title("countries"), do: dgettext("product_analytics", "Countries")
  def block_title("regions"), do: dgettext("product_analytics", "Regions")
  def block_title("os"), do: dgettext("product_analytics", "Operating systems")
  def block_title("apps"), do: dgettext("product_analytics", "Apps compared")
  def block_title("versions"), do: dgettext("product_analytics", "App versions")
  def block_title("builds"), do: dgettext("product_analytics", "Builds")
  def block_title("platforms"), do: dgettext("product_analytics", "Platforms")
  def block_title("devices"), do: dgettext("product_analytics", "Devices")
  def block_title("browsers"), do: dgettext("product_analytics", "Browsers")
  def block_title(other), do: other

  attr :block, :map, required: true
  attr :data, :map, required: true
  attr :ov, :map, required: true
  attr :filters, :map, required: true
  attr :query, :map, required: true
  attr :locale, :string, required: true
  attr :dims, :map, required: true
  attr :app_names, :map, required: true

  defp overview_block(%{block: %{id: "kpis"}} = assigns) do
    assigns =
      assign(assigns,
        cur: assigns.ov.current,
        change: assigns.ov.change,
        compare: dgettext("product_analytics", "vs. previous period")
      )

    ~H"""
    <.kpi_row label={dgettext("product_analytics", "Key figures of the period")}>
      <.tile
        id="kpi-users"
        label={dgettext("product_analytics", "Daily users")}
        value={ratio(@cur.users, @locale)}
        change={@change.users}
        compare_label={@change.users && @compare}
        term={:users}
        locale={@locale}
      />
      <.tile
        id="kpi-sessions"
        label={dgettext("product_analytics", "Sessions")}
        value={count(@cur.sessions, @locale)}
        change={@change.sessions}
        compare_label={@change.sessions && @compare}
        term={:sessions}
        locale={@locale}
      />
      <.tile
        id="kpi-duration"
        label={dgettext("product_analytics", "Median session duration")}
        value={seconds(@cur.median_duration_s)}
        change={@change.median_duration_s}
        compare_label={@change.median_duration_s && @compare}
        term={:median_duration}
        locale={@locale}
      />
      <.tile
        id="kpi-events"
        label={dgettext("product_analytics", "Events")}
        value={count(@cur.events, @locale)}
        change={@change.events}
        compare_label={@change.events && @compare}
        term={:events}
        locale={@locale}
      />
      <.tile
        id="kpi-eps"
        label={dgettext("product_analytics", "Events per session")}
        value={ratio(@cur.events_per_session, @locale)}
        change={@change.events_per_session}
        compare_label={@change.events_per_session && @compare}
        term={:events_per_session}
        locale={@locale}
      />
      <.tile
        id="kpi-active"
        label={dgettext("product_analytics", "Active installations")}
        value={count(@cur.active_installations, @locale)}
        change={@change.active_installations}
        compare_label={@change.active_installations && @compare}
        term={:active_installations}
        locale={@locale}
      />
      <.tile
        id="kpi-new"
        label={dgettext("product_analytics", "New installations")}
        value={count(@cur.new_installations, @locale)}
        change={@change.new_installations}
        compare_label={@change.new_installations && @compare}
        term={:new_installations}
        locale={@locale}
      />
      <.tile
        id="kpi-returning"
        label={dgettext("product_analytics", "Returning installations")}
        value={count(@cur.returning_installations, @locale)}
        term={:returning_installations}
        locale={@locale}
      />
    </.kpi_row>
    """
  end

  defp overview_block(%{block: %{id: "windows"}} = assigns) do
    ~H"""
    <p class="muted">
      {dgettext("product_analytics", "Up to %{date}.", date: day(@filters.to, @locale))} {definition_text(:active_windows)}
    </p>
    <.kpi_row label={dgettext("product_analytics", "Active installations by window")}>
      <.tile
        :for={
          {key, label} <- [
            d1: dgettext("product_analytics", "Last day"),
            d7: dgettext("product_analytics", "Last 7 days"),
            d30: dgettext("product_analytics", "Last 30 days"),
            d90: dgettext("product_analytics", "Last 90 days")
          ]
        }
        id={"kpi-window-#{key}"}
        label={label}
        value={count(Map.get(@ov.windows, key), @locale)}
        locale={@locale}
      />
    </.kpi_row>
    """
  end

  defp overview_block(%{block: %{id: "trend"}} = assigns) do
    ~H"""
    <div class="sxCard">
      <.chart
        id="usage-dau"
        title={trend_title(@filters.granularity)}
        buckets={@data.series}
        granularity={@filters.granularity}
        locale={@locale}
        incomplete_label={today_label()}
        series={[
          %{
            key: "users",
            label: dgettext("product_analytics", "Users"),
            color: 4,
            format: :int,
            values: Enum.map(@data.series, & &1.users)
          },
          %{
            key: "active",
            label: dgettext("product_analytics", "Active installations"),
            color: 1,
            format: :int,
            values: Enum.map(@data.series, & &1.active_installations)
          }
        ]}
      />
    </div>
    """
  end

  defp overview_block(%{block: %{id: "activity"}} = assigns) do
    ~H"""
    <div class="sxGrid2">
      <div class="sxCard">
        <.chart
          id="usage-new-returning"
          kind={:bars}
          height={150}
          title={dgettext("product_analytics", "New and returning installations")}
          buckets={@data.series}
          granularity={@filters.granularity}
          locale={@locale}
          incomplete_label={today_label()}
          series={[
            %{
              key: "new",
              label: dgettext("product_analytics", "New"),
              color: 3,
              format: :int,
              values: Enum.map(@data.series, & &1.new_installations)
            },
            %{
              key: "returning",
              label: dgettext("product_analytics", "Returning"),
              color: 1,
              format: :int,
              values: Enum.map(@data.series, & &1.returning_installations)
            }
          ]}
        />
      </div>
      <div class="sxCard">
        <.chart
          id="usage-sessions"
          height={150}
          title={dgettext("product_analytics", "Sessions and events")}
          buckets={@data.series}
          granularity={@filters.granularity}
          locale={@locale}
          incomplete_label={today_label()}
          series={[
            %{
              key: "sessions",
              label: dgettext("product_analytics", "Sessions"),
              color: 5,
              format: :int,
              values: Enum.map(@data.series, & &1.sessions)
            },
            %{
              key: "events",
              label: dgettext("product_analytics", "Events"),
              color: 2,
              format: :int,
              values: Enum.map(@data.series, & &1.events)
            }
          ]}
        />
      </div>
    </div>
    """
  end

  defp overview_block(%{block: %{id: "compare"}} = assigns) do
    events = DashboardLayout.events([assigns.block])
    assigns = assign(assigns, events: events, slots: events ++ if(length(events) < 8, do: [""], else: []))

    ~H"""
    <form id="usage-compare-form" class="sxFilters" phx-change="compare_events" phx-submit="compare_events">
      <div class="sxFilterGrid">
        <label :for={{name, i} <- Enum.with_index(@slots)} class="sxField">
          <span>{dgettext("product_analytics", "Event %{n}", n: i + 1)}</span>
          <input
            type="text"
            name={"events[#{i}]"}
            value={name}
            maxlength="60"
            list="usage-compare-events"
            autocomplete="off"
            phx-debounce="600"
          />
        </label>
      </div>
      <datalist id="usage-compare-events"><option :for={v <- Map.get(@dims, :events, [])} value={v}></option></datalist>
    </form>
    <p :if={@events == []} class="sxChartEmpty">
      {dgettext("product_analytics", "Choose up to 8 events to compare their counts over time.")}
    </p>
    <div :if={@events != [] and @data.compare} class="sxCard">
      <.chart
        id="usage-compare"
        title={dgettext("product_analytics", "Events")}
        buckets={@data.compare.buckets}
        granularity={@filters.granularity}
        locale={@locale}
        incomplete_label={today_label()}
        series={
          for {s, i} <- Enum.with_index(@data.compare.series) do
            %{key: "e#{i}", label: s.name, color: i + 1, format: :int, values: s.values}
          end
        }
      />
    </div>
    """
  end

  defp overview_block(%{block: %{id: id}} = assigns)
       when id in ~w(countries regions os versions builds platforms devices browsers) do
    assigns =
      assign(assigns,
        rows: Map.get(assigns.data.breakdowns, id, []),
        filter:
          %{
            "versions" => "version",
            "platforms" => "platform",
            "countries" => "country",
            "devices" => "device",
            "browsers" => "browser"
          }[id]
      )

    ~H"""
    <.breakdown
      id={"usage-#{@block.id}"}
      title={block_title(@block.id)}
      rows={@rows}
      locale={@locale}
      platform={@block.id == "platforms"}
      country={@block.id == "countries"}
      filter={@filter}
      query={@query}
    />
    """
  end

  defp overview_block(%{block: %{id: "apps"}} = assigns) do
    ~H"""
    <section class="sxSection" aria-labelledby="usage-apps-title">
      <.section_head
        id="usage-apps-title"
        title={block_title("apps")}
        description={
          dgettext(
            "product_analytics",
            "Change compared with the previous period of the same length. Choose an app to see its versions and builds."
          )
        }
        level={3}
      />
      <p :if={@data.apps == []} class="sxChartEmpty">{dgettext("product_analytics", "No data in this period.")}</p>
      <div :if={@data.apps != []} class="sxCard flush">
        <div class="tableWrap sxTableWrap">
          <table class="compact">
            <caption class="srOnly">{block_title("apps")}</caption>
            <thead>
              <tr>
                <th scope="col">{dgettext("product_analytics", "App")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Active installations")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Change")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Sessions")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Change")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Events")}</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={row <- @data.apps} data-app={row.app_id}>
                <th scope="row">
                  <.link patch={href("/usage", @query, %{"app" => row.app_id})}>{app_name(@app_names, row.app_id)}</.link>
                </th>
                <td class="num">{count(row.active_installations, @locale)}</td>
                <td class="num">{signed(row.installations_change, @locale) || dash()}</td>
                <td class="num">{count(row.sessions, @locale)}</td>
                <td class="num">{signed(row.sessions_change, @locale) || dash()}</td>
                <td class="num">{count(row.events, @locale)}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
    </section>
    """
  end

  defp overview_block(assigns), do: ~H""

  defp trend_title(:hour), do: dgettext("product_analytics", "Users and active installations per hour")
  defp trend_title(:week), do: dgettext("product_analytics", "Users and active installations per week")
  defp trend_title(:month), do: dgettext("product_analytics", "Users and active installations per month")
  defp trend_title(_), do: dgettext("product_analytics", "Daily users and active installations")

  defp seconds(nil), do: dash()
  defp seconds(s), do: MetriOwlWeb.ProductAnalyticsLive.SessionsTab.duration(round(s))

  defp today_label, do: dgettext("product_analytics", "Today (still running)")

  defp clock(%NaiveDateTime{} = at), do: Calendar.strftime(at, "%H:%M:%S")
  defp clock(_), do: dash()

  defp props_text(props) when map_size(props) == 0, do: dash()
  defp props_text(props), do: Enum.map_join(Enum.sort(props), ", ", fn {k, v} -> "#{k}=#{inspect_value(v)}" end)

  defp inspect_value(v) when is_binary(v), do: v
  defp inspect_value(v), do: to_string(v)

  defp cohort_share(nil, _size, _locale), do: dash()
  defp cohort_share(_n, 0, _locale), do: dash()
  defp cohort_share(n, size, locale), do: share(n / size, locale)

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :rows, :list, required: true
  attr :locale, :string, required: true
  attr :platform, :boolean, default: false
  attr :country, :boolean, default: false
  attr :filter, :string, default: nil
  attr :query, :map, default: %{}

  defp breakdown(assigns) do
    ~H"""
    <section class="sxSection" aria-labelledby={"#{@id}-title"}>
      <.section_head id={"#{@id}-title"} title={@title} level={3} />
      <p :if={@rows == []} class="sxChartEmpty">{dgettext("product_analytics", "No data in this period.")}</p>
      <div :if={@rows != []} class="sxCard flush">
        <div class="tableWrap sxTableWrap">
          <table class="compact">
            <caption class="srOnly">{@title}</caption>
            <thead>
              <tr>
                <th scope="col">{@title}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Installations")}</th>
                <th scope="col">{dgettext("product_analytics", "Share")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Sessions")}</th>
                <th scope="col" class="num">{dgettext("product_analytics", "Events")}</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={row <- @rows}>
                <th scope="row">
                  <.link :if={@filter && row.value != ""} patch={href("/usage", @query, %{@filter => row.value})}>
                    {row_label(row.value, @platform, @country)}
                  </.link>
                  <span :if={!@filter || row.value == ""}>{row_label(row.value, @platform, @country)}</span>
                </th>
                <td class="num">{count(row.active_installations, @locale)}</td>
                <td><.share_cell value={row.share} label={value_label(row.value)} locale={@locale} /></td>
                <td class="num">{count(row.sessions, @locale)}</td>
                <td class="num">{count(row.events, @locale)}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
    </section>
    """
  end

  defp row_label(value, true, _country), do: platform_name(value)
  defp row_label("", _platform, true), do: dgettext("product_analytics", "Unknown")
  defp row_label(value, _platform, true), do: country_name(value)
  defp row_label(value, _platform, _country), do: value_label(value)

  @doc false
  def apps_for(actor), do: Query.accessible_apps(actor)
end
