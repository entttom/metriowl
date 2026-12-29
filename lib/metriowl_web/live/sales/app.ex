defmodule MetriOwlWeb.SalesLive.App do
  @moduledoc """
  `/sales/apps/:id`: sales of one app. Tabs (`?tab=`): overview, countries and platforms, funnel, subscriptions,
  releases (before/after), reviews and revenue. Filters as on `/sales` (without the app selector). An app the actor
  may not access is a 404, exactly like an unknown one.
  """
  use MetriOwlWeb, :live_view

  import MetriOwlWeb.SalesComponents

  alias MetriOwl.Actor
  alias MetriOwl.Sales.{Access, Combined, Filters, Metrics, ReleaseImpact}
  alias MetriOwlWeb.SalesLive.{Sections, State}

  @tabs ~w(overview geo funnel subscriptions releases reviews)

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    actor = socket.assigns.current_actor

    case State.fetch_app(actor, id) do
      nil ->
        raise MetriOwlWeb.ReviewsLive.NotFoundError

      app ->
        {:ok,
         assign(socket,
           app: app,
           page_title: app.name,
           financial?: Access.financial?(actor),
           can_admin?: Actor.admin?(actor),
           stores: Metrics.stores(actor),
           tab: "overview"
         )}
    end
  end

  @impl true
  def handle_params(params, _uri, socket) do
    actor = socket.assigns.current_actor
    app = socket.assigns.app
    tab = if params["tab"] in @tabs, do: params["tab"], else: "overview"
    filters = State.parse(params, actor, app_id: app.id)
    tab_changed? = tab != socket.assigns.tab

    {:noreply,
     socket
     |> assign(tab: tab, filters: filters, query: State.to_query(filters, drop: ["apps"]))
     |> load(actor, app, tab, filters, tab_changed?)}
  end

  defp load(socket, actor, app, tab, filters, reset?) do
    assign_async(socket, :data, fn -> {:ok, %{data: fetch(tab, actor, app, filters)}} end, reset: reset?)
  end

  defp fetch("overview", actor, _app, filters) do
    by_store = if "google_play" in Metrics.stores(actor), do: Metrics.by_store(actor, filters), else: []
    ov = Metrics.overview(actor, filters)
    # One day is no curve: the charts then show the days before it, too.
    trend = if filters.period == 1, do: Metrics.overview(actor, Filters.trend_filters(filters)), else: ov
    %{ov: ov, trend: trend, by_store: by_store}
  end

  defp fetch("geo", actor, _app, filters) do
    %{
      countries: Metrics.by_country(actor, filters),
      platforms: Metrics.by_platform(actor, filters),
      products: Metrics.by_product(actor, filters),
      availability: Metrics.availability(actor, filters)
    }
  end

  defp fetch("funnel", actor, _app, filters), do: %{funnel: Metrics.funnel(actor, filters)}
  defp fetch("subscriptions", actor, _app, filters), do: %{subscriptions: Metrics.subscriptions(actor, filters)}

  defp fetch("releases", actor, app, filters) do
    opts =
      [window_days: 14, limit: 10] ++
        Enum.reject([country: filters.country, platform: filters.platform], &is_nil(elem(&1, 1)))

    %{
      impacts: ReleaseImpact.compare(actor, app.id, opts),
      availability: Metrics.availability(actor, filters)
    }
  end

  defp fetch("reviews", actor, _app, filters), do: %{combined: Combined.series(actor, Filters.trend_filters(filters))}

  @impl true
  def handle_event("filter", params, socket) do
    query =
      State.form_query(params, socket.assigns.filters, socket.assigns.current_actor,
        apps: false,
        drop: ["apps"],
        app_id: socket.assigns.app.id
      )

    {:noreply, push_patch(socket, to: app_tab_href(socket.assigns.app, query, socket.assigns.tab))}
  end

  defp app_tab_href(app, query, tab) do
    State.href("/sales/apps/#{app.id}", query, %{"tab" => if(tab == "overview", do: nil, else: tab)})
  end

  defp tab_items(assigns) do
    for {key, label} <- [
          {"overview", dgettext("sales", "Overview")},
          {"geo", dgettext("sales", "Countries & platforms")},
          {"funnel", dgettext("sales", "Funnel")},
          {"subscriptions", dgettext("sales", "Subscriptions")},
          {"releases", dgettext("sales", "Releases")},
          {"reviews", dgettext("sales", "Reviews & revenue")}
        ] do
      %{key: key, label: label, href: app_tab_href(assigns.app, assigns.query, key)}
    end
  end

  defp stores_of(%{ov: ov}), do: Enum.map(ov.stores, & &1.store)
  defp stores_of(%{funnel: f}), do: f.stores
  defp stores_of(_), do: []

  defp availability_of(%{ov: ov}), do: ov.availability
  defp availability_of(%{funnel: f}), do: f.availability
  defp availability_of(%{subscriptions: s}), do: s.availability
  defp availability_of(%{combined: c}), do: c.availability
  defp availability_of(%{availability: a}), do: a

  defp export_kinds("geo"), do: ~w(countries platforms products)
  defp export_kinds("funnel"), do: ~w(funnel installs)
  defp export_kinds("reviews"), do: ~w(combined)
  defp export_kinds("overview"), do: ~w(daily)
  defp export_kinds(_), do: ~w(daily countries platforms products)

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        tabs: tab_items(assigns),
        query_extra: if(assigns.tab == "overview", do: %{}, else: %{"tab" => assigns.tab}),
        currencies: []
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
          title={@app.name}
          back={%{href: "/sales", label: dgettext("sales", "Sales & revenue")}}
          description={
            if "google_play" in @stores,
              do:
                dgettext(
                  "sales",
                  "Sales, funnel and releases of this app in the App Store and on Google Play. Apple report days are Pacific days, Google Play orders UTC days."
                ),
              else: dgettext("sales", "Sales, funnel and releases of this app. Apple report days (PT).")
          }
        >
          <:actions>
            <Sections.export_menu filters={@filters} financial={@financial?} drop={["apps"]} kinds={export_kinds(@tab)} />
            <.link navigate={"/reviews?app=#{@app.id}"} class="button ghost sm">{dgettext("sales", "Open reviews")}</.link>
            <.link navigate={"/aso/apps/#{@app.id}"} class="button ghost sm">{dgettext("sales", "Store listing (ASO)")}</.link>
          </:actions>
        </.page_header>

        <.filter_bar
          filters={@filters}
          path={"/sales/apps/#{@app.id}"}
          fields={[:range, :granularity, :compare, :store, :country, :platform, :kind, :currency]}
          stores={@stores}
          locale={@locale}
          financial={@financial?}
          drop={["apps"]}
          query_extra={@query_extra}
        />
        <.tabs items={@tabs} current={@tab} label={dgettext("sales", "Sections of this app")} />

        <.async_boundary :let={data} result={@data}>
          <.tab_content tab={@tab} data={data} locale={@locale} financial={@financial?} can_admin={@can_admin?} />
        </.async_boundary>
      </div>
    </Layouts.app>
    """
  end

  attr :tab, :string, required: true
  attr :data, :map, required: true
  attr :locale, :string, required: true
  attr :financial, :boolean, required: true
  attr :can_admin, :boolean, default: false

  defp tab_content(assigns) do
    assigns = assign(assigns, availability: availability_of(assigns.data))

    ~H"""
    <%= if @availability.status == :no_source do %>
      <.no_source_state locale={@locale} can_admin={@can_admin} />
    <% else %>
      <.availability_banner availability={@availability} locale={@locale} can_admin={@can_admin} />
      <.tab_body tab={@tab} data={@data} locale={@locale} financial={@financial} />
      <.data_footnote availability={@availability} locale={@locale} />
      <Sections.definitions financial={@financial} stores={stores_of(@data)} />
    <% end %>
    """
  end

  attr :tab, :string, required: true
  attr :data, :map, required: true
  attr :locale, :string, required: true
  attr :financial, :boolean, required: true

  defp tab_body(%{tab: "overview"} = assigns) do
    ~H"""
    <Sections.kpi_section ov={@data.ov} locale={@locale} financial={@financial} />
    <Sections.stores_section by_store={@data.by_store} ov={@data.ov} locale={@locale} financial={@financial} />
    <Sections.series_section ov={@data.trend} locale={@locale} financial={@financial} />
    """
  end

  defp tab_body(%{tab: "geo"} = assigns) do
    ~H"""
    <Sections.breakdown_section
      countries={@data.countries}
      platforms={@data.platforms}
      locale={@locale}
      financial={@financial}
    />
    <Sections.products_section rows={@data.products} locale={@locale} financial={@financial} />
    """
  end

  defp tab_body(%{tab: "funnel"} = assigns) do
    ~H"""
    <Sections.funnel_section
      :if={"apple" in @data.funnel.stores or @data.funnel.stores == []}
      funnel={@data.funnel}
      locale={@locale}
    />
    <Sections.google_installs_section funnel={@data.funnel} locale={@locale} />
    """
  end

  defp tab_body(%{tab: "subscriptions"} = assigns) do
    ~H"""
    <Sections.subscriptions_section data={@data.subscriptions} locale={@locale} />
    """
  end

  defp tab_body(%{tab: "releases"} = assigns) do
    ~H"""
    <Sections.releases_section impacts={@data.impacts} locale={@locale} financial={@financial} />
    """
  end

  defp tab_body(%{tab: "reviews"} = assigns) do
    ~H"""
    <Sections.combined_section combined={@data.combined} locale={@locale} financial={@financial} />
    """
  end
end
