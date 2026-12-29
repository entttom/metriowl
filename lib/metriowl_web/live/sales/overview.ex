defmodule MetriOwlWeb.SalesLive.Overview do
  @moduledoc """
  `/sales`: sales and downloads of all accessible apps, as personal, customisable dashboards
  (`MetriOwl.Sales.Dashboards`).

  * Filters live in the URL (period presets, range, granularity, comparison, apps, country, platform, store, currency,
    product type, activity). Without filter params the page shows the filters stored in the dashboard; every filter
    change made on the page (form, preset, reset) is saved into the dashboard, so the filters follow the user to every
    device. A link that arrives with filter params shows them without overwriting the dashboard.
  * `?d=<id>` picks a dashboard; without it the dashboard used last opens.
  * The blocks (`MetriOwl.Sales.DashboardLayout`) render in the stored order and width; collapsed and hidden blocks
    load no data. The customise mode moves (drag and drop via the `SalesBoard` hook, or arrows), resizes, hides and
    configures blocks; every change is saved right away.
  * The figures load in the background (`assign_async`) and keep the previous render (dimmed) while a new filter set
    loads. Money is rendered per currency and only for financial actors; the filter "Amounts" (`amounts`) switches the
    earnings charts to converted amounts (target currency of `MetriOwl.Sales.Preferences`) or payouts.
  * Chart blocks (`MetriOwl.Sales.Charts`, `MetriOwlWeb.SalesLive.ChartBlock`) can be added several times,
    configured, removed and pinned to the overview; the legend hides series, a click on a period shows its details.
    Hidden series, the chosen currency and the open detail are kept per block for the visit only.
  """
  use MetriOwlWeb, :live_view

  import MetriOwlWeb.SalesComponents

  alias MetriOwl.Actor
  alias MetriOwl.Reviews.AppMerge
  alias MetriOwl.Sales.{Access, Charts, Combined, DashboardLayout, Dashboards, Filters, HomeViews, Metrics, Preferences}
  alias MetriOwlWeb.I18n
  alias MetriOwlWeb.SalesLive.{Board, ChartBlock, Sections, State}

  @fields [:range, :granularity, :compare, :apps, :store, :country, :platform, :currency, :kind, :activity, :amounts]

  @impl true
  def mount(_params, _session, socket) do
    actor = socket.assigns.current_actor

    apps = State.accessible_apps(actor)

    {:ok,
     assign(socket,
       page_title: dgettext("sales", "Sales & revenue"),
       apps: apps,
       # Copies of one App Store app (two keys of one Apple team) split its figures over two cards; admins can merge
       # them under Store accounts.
       duplicate_names: if(Actor.admin?(actor), do: duplicate_names(apps), else: []),
       stores: Metrics.stores(actor),
       financial?: Access.financial?(actor),
       can_admin?: Actor.admin?(actor),
       dashboards: Dashboards.ensure(actor, socket.assigns.locale),
       templates: Dashboards.templates(actor),
       dashboard: nil,
       board_layout: DashboardLayout.default(),
       editing: false,
       loaded: nil,
       patched?: false,
       target: Preferences.target_currency(actor),
       target_currencies: if(Access.financial?(actor), do: Preferences.currencies(), else: []),
       chart_ui: %{}
     )
     |> assign_new(:charts, fn -> Phoenix.LiveView.AsyncResult.ok(%{}) end)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    actor = socket.assigns.current_actor
    dashboard = Dashboards.pick(socket.assigns.dashboards, params["d"])
    switched? = dashboard && (is_nil(socket.assigns.dashboard) or socket.assigns.dashboard.id != dashboard.id)
    url_filters = Map.take(params, Dashboards.filter_keys())

    filter_params =
      cond do
        url_filters != %{} -> url_filters
        dashboard -> Dashboards.filters(dashboard)
        true -> %{}
      end

    filters = State.parse(filter_params, actor, apps: socket.assigns.apps)
    query = State.to_query(filters)

    # Changes made on the page (patches after the first render) are remembered; a link opened from elsewhere is not.
    dashboard =
      cond do
        is_nil(dashboard) ->
          nil

        socket.assigns.patched? and url_filters != %{} ->
          saved(Dashboards.save_filters(actor, dashboard, query), dashboard)

        switched? and socket.assigns.patched? ->
          saved(Dashboards.touch(actor, dashboard), dashboard)

        true ->
          dashboard
      end

    {:noreply,
     socket
     |> assign(
       dashboard: dashboard,
       dashboards: replace(socket.assigns.dashboards, dashboard),
       board_layout: Dashboards.layout(dashboard),
       editing: socket.assigns.editing and not switched?,
       filters: filters,
       query: query,
       patched?: true
     )
     |> load(true)}
  end

  defp duplicate_names(apps), do: apps |> AppMerge.duplicate_groups() |> Enum.map(&hd(&1).name)

  defp saved({:ok, dashboard}, _fallback), do: dashboard
  defp saved({:error, _}, fallback), do: fallback

  defp replace(dashboards, nil), do: dashboards
  defp replace(dashboards, dashboard), do: Enum.map(dashboards, &if(&1.id == dashboard.id, do: dashboard, else: &1))

  # Loads the data of the open blocks. `force?` reloads everything (new filters); otherwise only when a block that was
  # closed opens.
  defp load(socket, force?) do
    open = DashboardLayout.open_ids(socket.assigns.board_layout)

    if force? or not MapSet.subset?(open, socket.assigns.loaded || MapSet.new()) do
      socket |> assign(loaded: open) |> start_async_loads(open)
    else
      socket
    end
  end

  defp start_async_loads(socket, open) do
    actor = socket.assigns.current_actor
    filters = socket.assigns.filters
    google? = "google_play" in socket.assigns.stores
    on? = &MapSet.member?(open, &1)

    socket
    |> assign_async(
      :overview,
      fn ->
        {:ok,
         %{
           overview: %{
             ov: Metrics.overview(actor, filters),
             apps: if(on?.("apps"), do: Metrics.apps_overview(actor, filters), else: []),
             by_store: if(google? and on?.("stores"), do: Metrics.by_store(actor, filters), else: [])
           }
         }}
      end,
      reset: false
    )
    |> assign_async(
      :breakdowns,
      fn ->
        {:ok,
         %{
           breakdowns: %{
             countries: if(on?.("breakdown"), do: Metrics.by_country(actor, filters), else: []),
             platforms: if(on?.("breakdown"), do: Metrics.by_platform(actor, filters), else: []),
             products: if(on?.("products"), do: Metrics.by_product(actor, filters), else: []),
             subscriptions: if(on?.("subscriptions"), do: Metrics.subscriptions(actor, filters))
           }
         }}
      end,
      reset: false
    )
    |> assign_async(
      :combined,
      fn -> {:ok, %{combined: if(on?.("combined"), do: Combined.series(actor, Filters.trend_filters(filters)))}} end,
      reset: false
    )
    |> load_charts()
  end

  # Builds every open chart block in the background (also after a legend click or a currency switch).
  defp load_charts(socket) do
    actor = socket.assigns.current_actor
    filters = Filters.trend_filters(socket.assigns.filters)
    target = socket.assigns.target
    ui = socket.assigns.chart_ui

    blocks =
      Enum.filter(socket.assigns.board_layout, &(DashboardLayout.chart?(&1.id) and not &1.hidden and not &1.collapsed))

    assign_async(
      socket,
      :charts,
      fn ->
        {:ok,
         %{
           charts:
             Map.new(blocks, fn block ->
               state = Map.get(ui, block.id, %{})

               {block.id,
                Charts.build(actor, filters, block.settings,
                  target: target,
                  currency: state[:currency],
                  hidden: state[:hidden] || []
                )}
             end)
         }}
      end,
      reset: false
    )
  end

  defp chart_state(socket, id, fun) do
    ui = Map.update(socket.assigns.chart_ui, id, fun.(%{}), fun)
    assign(socket, chart_ui: ui)
  end

  # ------------------------------------------------------------------------------------------------ events: filters

  @impl true
  def handle_event("filter", params, socket) do
    socket = maybe_set_target(socket, params["target"])
    query = State.form_query(params, socket.assigns.filters, socket.assigns.current_actor, apps: socket.assigns.apps)
    {:noreply, push_patch(socket, to: href(socket, query))}
  end

  # ------------------------------------------------------------------------------------------------ events: charts

  def handle_event("chart_add", _params, socket) do
    settings = %{"metric" => if(socket.assigns.financial?, do: "earnings", else: "downloads")}

    case DashboardLayout.add_chart(socket.assigns.board_layout, settings, available(socket.assigns.stores)) do
      {:ok, layout, id} ->
        {:noreply, socket |> change_layout(layout) |> push_event("board_scroll_to", %{id: "sales-block-#{id}"})}

      {:error, :limit} ->
        {:noreply, put_flash(socket, :error, I18n.error_message(HomeViews.limit_error(), socket.assigns.locale))}
    end
  end

  def handle_event("block_remove", %{"id" => id}, socket) do
    {:noreply,
     socket
     |> assign(chart_ui: Map.delete(socket.assigns.chart_ui, id))
     |> change_layout(DashboardLayout.remove(socket.assigns.board_layout, id))}
  end

  def handle_event("chart_pin", %{"id" => id}, socket) do
    block = DashboardLayout.get(socket.assigns.board_layout, id)
    period = socket.assigns.filters.period || 30
    settings = Map.put(block.settings, "period", if(period in [7, 30, 90, 365], do: period, else: 30))

    case HomeViews.pin_chart(socket.assigns.current_actor, settings, socket.assigns.locale) do
      {:ok, _view} -> {:noreply, put_flash(socket, :info, dgettext("sales", "The chart is now on your overview."))}
      {:error, error} -> {:noreply, put_flash(socket, :error, I18n.error_message(error, socket.assigns.locale))}
    end
  end

  def handle_event("chart_toggle", %{"block" => id, "key" => key}, socket) when is_binary(key) do
    socket =
      chart_state(socket, id, fn state ->
        hidden = state[:hidden] || []
        hidden = if key in hidden, do: List.delete(hidden, key), else: [key | hidden]
        Map.put(state, :hidden, hidden)
      end)

    {:noreply, load_charts(socket)}
  end

  def handle_event("chart_currency", %{"block" => id, "currency" => currency}, socket) when is_binary(currency) do
    {:noreply, socket |> chart_state(id, &Map.put(&1, :currency, currency)) |> load_charts()}
  end

  def handle_event("chart_day", %{"block" => id, "index" => index}, socket) when is_integer(index) do
    with %{ok?: true, result: charts} <- socket.assigns.charts,
         %{buckets: buckets} <- Map.get(charts, id),
         %{date: _} = bucket <- Enum.at(buckets, index) do
      block = DashboardLayout.get(socket.assigns.board_layout, id)

      detail =
        Charts.detail(
          socket.assigns.current_actor,
          Filters.trend_filters(socket.assigns.filters),
          block.settings,
          bucket,
          target: socket.assigns.target
        )

      {:noreply, chart_state(socket, id, &Map.put(&1, :detail, detail))}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("chart_day", _params, socket), do: {:noreply, socket}

  def handle_event("chart_day_close", %{"block" => id}, socket) do
    {:noreply, chart_state(socket, id, &Map.delete(&1, :detail))}
  end

  # ------------------------------------------------------------------------------------------------ events: layout

  def handle_event("customize", _params, socket), do: {:noreply, assign(socket, editing: !socket.assigns.editing)}

  def handle_event("block_toggle", %{"id" => id}, socket) do
    block = DashboardLayout.get(socket.assigns.board_layout, id)

    {:noreply,
     change_layout(socket, DashboardLayout.update(socket.assigns.board_layout, id, %{collapsed: !block.collapsed}))}
  end

  def handle_event("block_width", %{"id" => id, "width" => width}, socket) do
    {:noreply, change_layout(socket, DashboardLayout.update(socket.assigns.board_layout, id, %{width: width}))}
  end

  def handle_event("block_hide", %{"id" => id}, socket) do
    {:noreply, change_layout(socket, DashboardLayout.update(socket.assigns.board_layout, id, %{hidden: true}))}
  end

  def handle_event("block_show", %{"id" => id}, socket) do
    layout = socket.assigns.board_layout

    if DashboardLayout.visible_count(layout, available(socket.assigns.stores)) >= DashboardLayout.max_visible() do
      {:noreply, put_flash(socket, :error, I18n.error_message(HomeViews.limit_error(), socket.assigns.locale))}
    else
      show_block(socket, layout, id)
    end
  end

  def handle_event("block_move", %{"id" => id, "dir" => dir}, socket) when dir in ["up", "down"] do
    direction = if dir == "up", do: :up, else: :down
    layout = DashboardLayout.move(socket.assigns.board_layout, id, direction, available(socket.assigns.stores))
    {:noreply, change_layout(socket, layout)}
  end

  def handle_event("block_order", %{"ids" => ids}, socket) when is_list(ids) do
    {:noreply, change_layout(socket, DashboardLayout.reorder(socket.assigns.board_layout, ids))}
  end

  def handle_event("block_setting", %{"block" => id} = params, socket) do
    settings = params |> Map.take(Map.keys(DashboardLayout.settings_spec(id))) |> Map.new()
    {:noreply, change_layout(socket, DashboardLayout.update(socket.assigns.board_layout, id, %{settings: settings}))}
  end

  def handle_event("layout_reset", _params, socket) do
    socket = assign(socket, chart_ui: %{})
    {:noreply, change_layout(socket, DashboardLayout.default())}
  end

  # ------------------------------------------------------------------------------------------------ events: dashboards

  # Events about the current dashboard need one (actors without a user, such as API tokens, have none).
  def handle_event(event, _params, %{assigns: %{dashboard: nil}} = socket)
      when event in ~w(dash_create dash_copy dash_rename dash_delete dash_publish),
      do: {:noreply, socket}

  def handle_event("dash_create", params, socket) do
    actor = socket.assigns.current_actor
    {from, default_name} = source(params["from"], socket)
    name = if blank?(params["name"]), do: default_name, else: params["name"]

    case Dashboards.create(actor, name, from) do
      {:ok, dashboard} ->
        {:noreply,
         socket
         |> assign(dashboards: Dashboards.list(actor), dashboard: nil, editing: false)
         |> put_flash(:info, dgettext("sales", "Dashboard “%{name}” created.", name: dashboard.name))
         |> push_patch(to: State.href("/sales", %{"d" => dashboard.id}))}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, I18n.error_message(error, socket.assigns.locale))}
    end
  end

  def handle_event("dash_copy", _params, socket) do
    handle_event("dash_create", %{"from" => "copy:" <> socket.assigns.dashboard.id}, socket)
  end

  def handle_event("dash_rename", %{"name" => name}, socket) do
    actor = socket.assigns.current_actor

    case Dashboards.rename(actor, socket.assigns.dashboard.id, name) do
      {:ok, dashboard} ->
        {:noreply,
         socket
         |> assign(dashboard: dashboard, dashboards: replace(socket.assigns.dashboards, dashboard))
         |> put_flash(:info, dgettext("sales", "Dashboard renamed."))}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, I18n.error_message(error, socket.assigns.locale))}
    end
  end

  def handle_event("dash_delete", _params, socket) do
    actor = socket.assigns.current_actor

    case Dashboards.delete(actor, socket.assigns.dashboard.id) do
      :ok ->
        {:noreply,
         socket
         |> assign(dashboards: Dashboards.list(actor), dashboard: nil, editing: false)
         |> put_flash(:info, dgettext("sales", "Dashboard deleted."))
         |> push_patch(to: "/sales")}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, I18n.error_message(error, socket.assigns.locale))}
    end
  end

  def handle_event("dash_publish", _params, socket) do
    actor = socket.assigns.current_actor

    case Dashboards.publish_template(actor, socket.assigns.dashboard.id, socket.assigns.dashboard.name) do
      {:ok, template} ->
        {:noreply,
         socket
         |> assign(templates: Dashboards.templates(actor))
         |> put_flash(:info, dgettext("sales", "“%{name}” is now a team template.", name: template.name))}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, I18n.error_message(error, socket.assigns.locale))}
    end
  end

  def handle_event("template_delete", %{"id" => id}, socket) do
    actor = socket.assigns.current_actor

    case Dashboards.delete_template(actor, id) do
      :ok ->
        {:noreply,
         socket
         |> assign(templates: Dashboards.templates(actor))
         |> put_flash(:info, dgettext("sales", "Team template deleted."))}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, I18n.error_message(error, socket.assigns.locale))}
    end
  end

  defp show_block(socket, layout, id) do
    # A block that comes back is put at the end of the visible blocks.
    {shown, rest} = Enum.split_with(layout, &(&1.id == id))
    {visible, hidden} = Enum.split_with(rest, &(not &1.hidden))
    shown = Enum.map(shown, &%{&1 | hidden: false, collapsed: false})
    {:noreply, change_layout(socket, visible ++ shown ++ hidden)}
  end

  defp maybe_set_target(socket, code) when is_binary(code) and code != "" do
    if code != socket.assigns.target and code in socket.assigns.target_currencies do
      case Preferences.set_personal_currency(socket.assigns.current_actor, code) do
        {:ok, _} -> assign(socket, target: code)
        {:error, _} -> socket
      end
    else
      socket
    end
  end

  defp maybe_set_target(socket, _code), do: socket

  defp source("preset:" <> key, socket), do: {{:preset, key}, Dashboards.preset_name(key, socket.assigns.locale)}
  defp source("template:" <> id, _socket), do: {{:template, id}, nil}
  defp source("copy:" <> id, _socket), do: {{:copy, id}, nil}
  defp source(_blank, _socket), do: {:blank, dgettext("sales", "New dashboard")}

  defp blank?(value), do: not is_binary(value) or String.trim(value) == ""

  defp change_layout(socket, layout) do
    layout = DashboardLayout.normalize(layout)

    socket =
      case socket.assigns.dashboard do
        nil ->
          assign(socket, board_layout: layout)

        dashboard ->
          case Dashboards.save_layout(socket.assigns.current_actor, dashboard, layout) do
            {:ok, dashboard} ->
              assign(socket,
                dashboard: dashboard,
                dashboards: replace(socket.assigns.dashboards, dashboard),
                board_layout: layout
              )

            {:error, error} ->
              put_flash(socket, :error, I18n.error_message(error, socket.assigns.locale))
          end
      end

    socket |> load(false) |> load_charts()
  end

  defp href(socket, query) do
    extra = if socket.assigns.dashboard, do: %{"d" => socket.assigns.dashboard.id}, else: %{}
    State.href("/sales", Map.merge(query, extra))
  end

  # ------------------------------------------------------------------------------------------------ render

  defp currencies(%{ok?: true, result: %{ov: ov}}), do: ov.currencies
  defp currencies(_), do: []

  # The install export only exists with a Google Play source.
  defp export_kinds(stores) do
    base = ~w(daily countries platforms products funnel combined)
    if "google_play" in stores, do: List.insert_at(base, 5, "installs"), else: base
  end

  # Blocks that exist for this workspace (the store comparison only with Google Play).
  defp available(stores) do
    if "google_play" in stores,
      do: DashboardLayout.blocks(),
      else: List.delete(DashboardLayout.blocks(), "stores")
  end

  @impl true
  def render(assigns) do
    available = available(assigns.stores)

    visible =
      Enum.filter(assigns.board_layout, &((&1.id in available or DashboardLayout.chart?(&1.id)) and not &1.hidden))

    assigns =
      assign(assigns,
        currencies: currencies(assigns.overview),
        available: available,
        visible: visible,
        first_id: visible |> List.first() |> then(&(&1 && &1.id)),
        last_id: visible |> List.last() |> then(&(&1 && &1.id)),
        query_extra: if(assigns.dashboard, do: %{"d" => assigns.dashboard.id}, else: %{})
      )

    ~H"""
    <Layouts.app
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
    >
      <div class="ixPage sxPage">
        <.page_header
          title={dgettext("sales", "Sales & revenue")}
          description={
            if "google_play" in @stores,
              do:
                dgettext(
                  "sales",
                  "App Store and Google Play side by side: downloads, installs, units sold and key figures. Missing data is shown as —."
                ),
              else:
                dgettext(
                  "sales",
                  "Downloads, units sold and key figures from the Apple reports. Missing data is shown as —."
                )
          }
        >
          <:actions>
            <Sections.export_menu filters={@filters} financial={@financial?} kinds={export_kinds(@stores)} />
            <.link :if={@can_admin?} navigate="/stores" class="button ghost sm">
              {dgettext("sales", "Store accounts")}
            </.link>
          </:actions>
        </.page_header>

        <Board.dashboard_bar
          :if={@dashboard}
          dashboards={@dashboards}
          current={@dashboard}
          templates={@templates}
          can_admin={@can_admin?}
          editing={@editing}
          locale={@locale}
        />

        <.filter_bar
          filters={@filters}
          path="/sales"
          apps={@apps}
          locale={@locale}
          financial={@financial?}
          currencies={@currencies}
          stores={@stores}
          fields={fields()}
          target_currency={@target}
          target_currencies={@target_currencies}
          query_extra={@query_extra}
          reset_query={%{"period" => "30"}}
        />

        <div :if={@duplicate_names != []} class="notice warn sxBanner" role="status" id="sales-duplicate-apps">
          <strong>
            {if length(@duplicate_names) == 1,
              do: dgettext("sales", "1 app exists twice"),
              else: dgettext("sales", "%{count} apps exist twice", count: length(@duplicate_names))}
          </strong>
          <p>
            {dgettext(
              "sales",
              "Two keys of the same Apple team imported these apps twice, so their figures are split over two cards: %{names}. Merge them under Store accounts; sales data, reviews and settings move to one app.",
              names: Enum.join(@duplicate_names, ", ")
            )}
          </p>
          <.link navigate="/stores#store-duplicates" class="button secondary sm">
            {dgettext("sales", "Merge duplicate apps")}
          </.link>
        </div>

        <Board.customize_panel :if={@editing} layout={@board_layout} available={@available} />

        <.async_boundary :let={data} result={@overview}>
          <%= if data.ov.availability.status == :no_source do %>
            <.no_source_state locale={@locale} can_admin={@can_admin?} />
          <% else %>
            <.availability_banner availability={data.ov.availability} locale={@locale} can_admin={@can_admin?} />
            <div
              class={["sxBoard", @editing && "sxBoardEditing"]}
              id="sales-board"
              phx-hook="SalesBoard"
              data-editing={to_string(@editing)}
            >
              <Board.block
                :for={block <- @visible}
                block={block}
                editing={@editing}
                first={block.id == @first_id}
                last={block.id == @last_id}
                financial={@financial?}
                amounts={@filters.amounts}
                pin={not is_nil(@dashboard)}
              >
                <.block_content
                  block={block}
                  data={data}
                  breakdowns={@breakdowns}
                  combined={@combined}
                  charts={@charts}
                  chart_ui={@chart_ui}
                  filters={@filters}
                  locale={@locale}
                  financial={@financial?}
                  can_admin={@can_admin?}
                  query={@query}
                />
              </Board.block>
            </div>
            <.data_footnote availability={data.ov.availability} locale={@locale} />
            <Sections.definitions financial={@financial?} stores={Enum.map(data.ov.stores, & &1.store)} />
          <% end %>
        </.async_boundary>
      </div>
    </Layouts.app>
    """
  end

  defp fields, do: @fields

  attr :block, :map, required: true
  attr :data, :map, required: true
  attr :breakdowns, :any, required: true
  attr :combined, :any, required: true
  attr :charts, :any, required: true
  attr :chart_ui, :map, required: true
  attr :filters, :map, required: true
  attr :locale, :string, required: true
  attr :financial, :boolean, required: true
  attr :can_admin, :boolean, required: true
  attr :query, :map, required: true

  defp block_content(%{block: %{id: "kpis"}} = assigns) do
    ~H"""
    <Sections.kpi_section ov={@data.ov} locale={@locale} financial={@financial} />
    """
  end

  defp block_content(%{block: %{id: "stores"}} = assigns) do
    ~H"""
    <Sections.stores_section by_store={@data.by_store} ov={@data.ov} locale={@locale} financial={@financial} />
    """
  end

  defp block_content(%{block: %{id: "series"}} = assigns) do
    ~H"""
    <Sections.series_section ov={@data.ov} locale={@locale} financial={@financial} />
    """
  end

  defp block_content(%{block: %{id: "apps"}} = assigns) do
    sort = DashboardLayout.setting(assigns.block, "sort")

    assigns =
      assign(assigns,
        view: DashboardLayout.setting(assigns.block, "view"),
        sort: if(sort == "revenue" and not assigns.financial, do: "downloads", else: sort),
        top: DashboardLayout.setting(assigns.block, "top")
      )

    ~H"""
    <Sections.apps_section
      rows={@data.apps}
      locale={@locale}
      financial={@financial}
      query={@query}
      view={@view}
      sort={@sort}
      top={@top}
      currency={@filters.currency}
    />
    """
  end

  defp block_content(%{block: %{id: "breakdown"}} = assigns) do
    ~H"""
    <.async_boundary :let={b} result={@breakdowns}>
      <Sections.breakdown_section
        countries={b.countries}
        platforms={b.platforms}
        locale={@locale}
        financial={@financial}
      />
    </.async_boundary>
    """
  end

  defp block_content(%{block: %{id: "subscriptions"}} = assigns) do
    ~H"""
    <.async_boundary :let={b} result={@breakdowns}>
      <Sections.subscriptions_section :if={b.subscriptions} data={b.subscriptions} locale={@locale} compact />
    </.async_boundary>
    """
  end

  defp block_content(%{block: %{id: "products"}} = assigns) do
    sort = DashboardLayout.setting(assigns.block, "sort")

    assigns =
      assign(assigns,
        sort: if(sort == "revenue" and not assigns.financial, do: "downloads", else: sort),
        top: DashboardLayout.setting(assigns.block, "top")
      )

    ~H"""
    <.async_boundary :let={b} result={@breakdowns}>
      <Sections.products_section
        rows={b.products}
        locale={@locale}
        financial={@financial}
        query={@query}
        sort={@sort}
        top={@top}
        currency={@filters.currency}
      />
    </.async_boundary>
    """
  end

  defp block_content(%{block: %{id: "combined"}} = assigns) do
    ~H"""
    <.async_boundary :let={combined} result={@combined}>
      <Sections.combined_section :if={combined} combined={combined} locale={@locale} financial={@financial} />
    </.async_boundary>
    """
  end

  defp block_content(%{block: %{id: "status"}} = assigns) do
    ~H"""
    <Sections.status_card
      availability={@data.ov.availability}
      locale={@locale}
      financial={@financial}
      can_admin={@can_admin}
    />
    """
  end

  defp block_content(%{block: %{id: "chart-" <> _}} = assigns) do
    ~H"""
    <.async_boundary :let={charts} result={@charts}>
      <ChartBlock.chart_block
        :if={Map.get(charts, @block.id)}
        id={"sales-chart-#{@block.id}"}
        block_id={@block.id}
        data={Map.get(charts, @block.id)}
        locale={@locale}
        detail={@chart_ui |> Map.get(@block.id, %{}) |> Map.get(:detail)}
      />
      <p :if={!Map.get(charts, @block.id)} class="sxChartEmpty">{dgettext("sales", "Loading …")}</p>
    </.async_boundary>
    """
  end

  defp block_content(assigns) do
    ~H""
  end
end
