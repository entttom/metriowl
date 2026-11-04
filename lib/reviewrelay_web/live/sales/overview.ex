defmodule ReviewRelayWeb.SalesLive.Overview do
  @moduledoc """
  `/sales`: sales and downloads of all accessible apps. Filters live in the URL (period presets, range, granularity,
  comparison, apps, country, platform, currency); the figures load in the background (`assign_async`) and keep the
  previous render (dimmed) while a new filter set loads. Money is rendered per currency and only for financial actors.
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.SalesComponents

  alias ReviewRelay.Actor
  alias ReviewRelay.Sales.{Access, Combined, Metrics}
  alias ReviewRelayWeb.SalesLive.{Sections, State}

  @impl true
  def mount(_params, _session, socket) do
    actor = socket.assigns.current_actor

    {:ok,
     assign(socket,
       page_title: dgettext("sales", "Sales & revenue"),
       apps: State.accessible_apps(actor),
       financial?: Access.financial?(actor),
       can_admin?: Actor.admin?(actor)
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    actor = socket.assigns.current_actor
    filters = State.parse(params, actor, apps: socket.assigns.apps)

    {:noreply, socket |> assign(filters: filters, query: State.to_query(filters)) |> load(actor, filters)}
  end

  defp load(socket, actor, filters) do
    socket
    |> assign_async(
      :overview,
      fn ->
        {:ok, %{overview: %{ov: Metrics.overview(actor, filters), apps: Metrics.apps_overview(actor, filters)}}}
      end,
      reset: false
    )
    |> assign_async(
      :breakdowns,
      fn ->
        {:ok,
         %{
           breakdowns: %{
             countries: Metrics.by_country(actor, filters),
             platforms: Metrics.by_platform(actor, filters),
             products: Metrics.by_product(actor, filters),
             subscriptions: Metrics.subscriptions(actor, filters)
           }
         }}
      end,
      reset: false
    )
    |> assign_async(:combined, fn -> {:ok, %{combined: Combined.series(actor, filters)}} end, reset: false)
  end

  @impl true
  def handle_event("filter", params, socket) do
    query = State.form_query(params, socket.assigns.filters, socket.assigns.current_actor, apps: socket.assigns.apps)
    {:noreply, push_patch(socket, to: State.href("/sales", query))}
  end

  defp currencies(%{ok?: true, result: %{ov: ov}}), do: ov.currencies
  defp currencies(_), do: []

  @impl true
  def render(assigns) do
    assigns = assign(assigns, currencies: currencies(assigns.overview))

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
            dgettext("sales", "Downloads, units sold and key figures from the Apple reports. Missing data is shown as —.")
          }
        >
          <:actions>
            <Sections.export_menu filters={@filters} financial={@financial?} />
            <.link :if={@can_admin?} navigate="/settings/sales" class="button ghost sm">
              {dgettext("sales", "Sales data settings")}
            </.link>
          </:actions>
        </.page_header>

        <.filter_bar
          filters={@filters}
          path="/sales"
          apps={@apps}
          locale={@locale}
          financial={@financial?}
          currencies={@currencies}
        />

        <.async_boundary :let={data} result={@overview}>
          <%= if data.ov.availability.status == :no_source do %>
            <.no_source_state locale={@locale} can_admin={@can_admin?} />
          <% else %>
            <.availability_banner availability={data.ov.availability} locale={@locale} can_admin={@can_admin?} />
            <Sections.kpi_section ov={data.ov} locale={@locale} financial={@financial?} />
            <Sections.series_section ov={data.ov} locale={@locale} financial={@financial?} />
            <Sections.apps_section rows={data.apps} locale={@locale} financial={@financial?} query={@query} />

            <.async_boundary :let={b} result={@breakdowns}>
              <Sections.breakdown_section
                countries={b.countries}
                platforms={b.platforms}
                locale={@locale}
                financial={@financial?}
              />
              <Sections.subscriptions_section data={b.subscriptions} locale={@locale} compact />
              <Sections.products_section rows={b.products} locale={@locale} financial={@financial?} query={@query} />
            </.async_boundary>

            <.async_boundary :let={combined} result={@combined}>
              <Sections.combined_section combined={combined} locale={@locale} financial={@financial?} />
            </.async_boundary>

            <Sections.status_card
              availability={data.ov.availability}
              locale={@locale}
              financial={@financial?}
              can_admin={@can_admin?}
            />
            <.data_footnote availability={data.ov.availability} locale={@locale} />
            <Sections.definitions financial={@financial?} />
          <% end %>
        </.async_boundary>
      </div>
    </Layouts.app>
    """
  end
end
