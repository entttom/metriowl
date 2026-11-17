defmodule ReviewRelayWeb.SalesLive.Sections do
  @moduledoc """
  Page sections shared by `/sales` and `/sales/apps/:id` (KPIs, time series, breakdowns, products, funnel,
  subscriptions, release impact, reviews and revenue, data status, definitions, CSV export). Pure function components
  over the result maps of `ReviewRelay.Sales.Metrics`, `Combined` and `ReleaseImpact`; they never compute figures,
  only arrange what the domain returned. Money appears only when the result carries the money keys, which the domain
  omits for non-financial actors.
  """
  use ReviewRelayWeb, :html

  import ReviewRelayWeb.InsightsComponents, only: [section_head: 1, sparkline: 1, kpi_row: 1, ix_empty: 1]
  import ReviewRelayWeb.SalesComponents

  alias ReviewRelayWeb.Format
  alias ReviewRelayWeb.SalesLive.State

  # ------------------------------------------------------------------------------------------------ export

  @export_kinds ~w(daily countries platforms products funnel installs combined)

  attr :filters, :map, required: true
  attr :financial, :boolean, default: false
  attr :kinds, :list, default: @export_kinds
  attr :id, :string, default: "sales-export"
  attr :drop, :list, default: []

  @doc "CSV download links (`GET /api/sales/export`) for the current filters."
  def export_menu(assigns) do
    query = State.to_query(assigns.filters, drop: assigns.drop)

    links =
      for kind <- assigns.kinds do
        %{kind: kind, label: export_label(kind), href: State.href("/api/sales/export", query, %{"kind" => kind})}
      end

    assigns = assign(assigns, links: links)

    ~H"""
    <details class="sxExport" id={@id} phx-mounted={JS.ignore_attributes(["open"])}>
      <summary class="button secondary sm">{dgettext("sales", "CSV export")}</summary>
      <div class="sxExportPanel">
        <ul>
          <li :for={link <- @links}>
            <a href={link.href} download data-export-kind={link.kind}>{link.label}</a>
          </li>
        </ul>
        <p class="muted">
          {if @financial,
            do:
              dgettext(
                "sales",
                "Amounts are exported per currency, one row per period and currency. Missing data is an empty cell."
              ),
            else: dgettext("sales", "The export contains no financial columns. Missing data is an empty cell.")}
        </p>
      </div>
    </details>
    """
  end

  def export_label("daily"), do: dgettext("sales", "Time series")
  def export_label("countries"), do: dgettext("sales", "Countries")
  def export_label("platforms"), do: dgettext("sales", "Platforms")
  def export_label("products"), do: dgettext("sales", "Products")
  def export_label("funnel"), do: dgettext("sales", "Funnel")
  def export_label("combined"), do: dgettext("sales", "Reviews and sales")
  def export_label("installs"), do: dgettext("sales", "Installs (Google Play)")
  def export_label("payouts"), do: dgettext("sales", "Payouts per fiscal month")
  def export_label(other), do: other

  # ------------------------------------------------------------------------------------------------ KPIs

  attr :ov, :map, required: true
  attr :locale, :string, required: true
  attr :financial, :boolean, required: true
  attr :id, :string, default: "kpi"

  @doc "KPI tiles with deltas against the comparison period."
  def kpi_section(assigns) do
    ov = assigns.ov
    current = ov.kpis.current
    delta = ov.kpis.delta || %{}
    compare = compare_label(ov.previous_range, assigns.locale)
    has_compare = ov.kpis.previous != nil and ov.kpis.delta != nil

    stores = Enum.map(Map.get(ov, :stores, []), & &1.store)

    assigns =
      assign(assigns,
        current: current,
        delta: delta,
        compare: if(has_compare, do: compare),
        has_compare: has_compare,
        analytics?: ov.availability[:measures][:analytics] == true,
        google?: google?(stores),
        apple?: stores == [] or "apple" in stores,
        through: ov |> Map.get(:comparison, %{}) |> Map.get(:through),
        several_stores?: length(ov |> Map.get(:comparison, %{}) |> Map.get(:stores, [])) > 1
      )

    ~H"""
    <section aria-labelledby={"#{@id}-title"} class="sxSection">
      <.section_head
        id={"#{@id}-title"}
        title={dgettext("sales", "Key figures")}
        description={range_label(@ov.filters.from, @ov.filters.to, @locale)}
      />
      <.kpi_row label={dgettext("sales", "Key figures")}>
        <.count_tile
          :if={@apple?}
          id={"#{@id}-downloads"}
          label={if @google?, do: dgettext("sales", "Downloads (App Store)"), else: dgettext("sales", "Downloads")}
          term={:downloads}
          value={@current.downloads}
          change={@has_compare && @delta[:downloads]}
          compare_label={@compare}
          locale={@locale}
        >
          <:foot>
            {dgettext("sales", "First-time %{first} · Re-downloads %{re}",
              first: count(@current.first_downloads, @locale),
              re: count(@current.redownloads, @locale)
            )}
          </:foot>
        </.count_tile>
        <.count_tile
          :if={@google?}
          id={"#{@id}-installs"}
          label={dgettext("sales", "Installs (Google Play)")}
          term={:installs}
          value={@current.installs}
          change={@has_compare && @delta[:installs]}
          compare_label={@compare}
          locale={@locale}
        >
          <:foot>{dgettext("sales", "Uninstalls: %{count}", count: count(@current.uninstalls, @locale))}</:foot>
        </.count_tile>
        <.count_tile
          id={"#{@id}-units"}
          label={if @google?, do: dgettext("sales", "Units sold (all stores)"), else: dgettext("sales", "Units sold")}
          term={:units_sold}
          value={@current.units_sold}
          change={@has_compare && @delta[:units_sold]}
          compare_label={@compare}
          locale={@locale}
        >
          <:foot>{dgettext("sales", "Transactions: %{count}", count: count(@current.transactions, @locale))}</:foot>
        </.count_tile>
        <.count_tile
          id={"#{@id}-refunds"}
          label={dgettext("sales", "Refunds")}
          term={:refunds}
          value={@current.refund_units}
          change={@has_compare && @delta[:refund_units]}
          compare_label={@compare}
          positive_is_good={false}
          locale={@locale}
        />
        <.count_tile
          :if={@apple?}
          id={"#{@id}-impressions"}
          label={dgettext("sales", "Impressions")}
          term={:impressions}
          value={@current.impressions}
          change={@has_compare && @delta[:impressions]}
          compare_label={@compare}
          locale={@locale}
        >
          <:foot :if={!@analytics?}>{dgettext("sales", "Analytics reports not available yet")}</:foot>
          <:foot :if={@analytics? and @google?}>{dgettext("sales", "App Store only")}</:foot>
        </.count_tile>
        <.count_tile
          :if={@apple?}
          id={"#{@id}-page-views"}
          label={dgettext("sales", "Product page views")}
          term={:page_views}
          value={@current.page_views}
          change={@has_compare && @delta[:page_views]}
          compare_label={@compare}
          locale={@locale}
        />
      </.kpi_row>
      <.kpi_row :if={@financial} label={dgettext("sales", "Money per currency")}>
        <.money_tile
          :if={@apple?}
          id={"#{@id}-proceeds"}
          label={if @google?, do: dgettext("sales", "Proceeds (App Store)"), else: dgettext("sales", "Proceeds")}
          term={:proceeds}
          money={@current[:proceeds]}
          change={@has_compare && @delta[:proceeds]}
          compare_label={@compare}
          locale={@locale}
        >
          <:foot :if={@google?}>{dgettext("sales", "Google Play reports no proceeds per sale")}</:foot>
        </.money_tile>
        <.money_tile
          id={"#{@id}-revenue"}
          label={
            if @google?,
              do: dgettext("sales", "Customer billing, all stores (incl. taxes)"),
              else: dgettext("sales", "Customer billing (incl. taxes)")
          }
          term={:revenue}
          money={@current[:revenue]}
          change={@has_compare && @delta[:revenue]}
          compare_label={@compare}
          locale={@locale}
        />
        <.money_tile
          :if={@apple?}
          id={"#{@id}-refund-proceeds"}
          label={dgettext("sales", "Refunded proceeds")}
          money={@current[:refund_proceeds]}
          change={@has_compare && @delta[:refund_proceeds]}
          compare_label={@compare}
          positive_is_good={false}
          locale={@locale}
        />
      </.kpi_row>
      <.finance_note :if={!@financial} text={finance_note_text()} />
      <p :if={@through} class="muted sxBannerNote" data-comparison-through>
        {if @several_stores?,
          do:
            dgettext(
              "sales",
              "Combined change against the comparison period: computed for the days up to %{date}, the last day every store has imported.",
              date: Format.date(@through, @locale)
            ),
          else:
            dgettext(
              "sales",
              "Change against the comparison period: computed for the days up to %{date}, the last imported day, and the same number of days of the comparison period.",
              date: Format.date(@through, @locale)
            )}
      </p>
    </section>
    """
  end

  # ------------------------------------------------------------------------------------------------ stores side by side

  attr :by_store, :list, required: true
  attr :ov, :map, required: true
  attr :locale, :string, required: true
  attr :financial, :boolean, required: true
  attr :id, :string, default: "stores"

  @doc """
  App Store and Google Play next to each other: each store with its own measures (downloads vs. installs), purchase
  counts, customer billing, proceeds (App Store only) and Google earnings lines, plus the availability of the store.
  Only rendered when Google Play is part of the data.
  """
  def stores_section(assigns) do
    assigns = assign(assigns, show: google?(Enum.map(assigns.by_store, & &1.store)))

    ~H"""
    <section :if={@show} aria-labelledby={"#{@id}-title"} class="sxSection" id="sales-stores">
      <.section_head
        id={"#{@id}-title"}
        title={dgettext("sales", "App Store and Google Play side by side")}
        description={
          dgettext(
            "sales",
            "Each store with its own measures. Downloads and installs are different measures and are not added up."
          )
        }
      />
      <div class="sxStoreCards">
        <article :for={row <- @by_store} class="sxCard sxStoreCard" data-store-card={row.store}>
          <header class="sxStoreHead">
            <h3><.store_badge store={row.store} /></h3>
            <span class={["badge dot", store_tone(row.availability.status)]}>
              {status_label(row.availability.status)}
            </span>
          </header>
          <dl class="sxFactGrid">
            <%= if row.store == "apple" do %>
              <div>
                <dt>{dgettext("sales", "Downloads")}</dt>
                <dd>{count(row.kpis.downloads, @locale)}</dd>
              </div>
              <div>
                <dt>{dgettext("sales", "First-time downloads")}</dt>
                <dd>{count(row.kpis.first_downloads, @locale)}</dd>
              </div>
              <div>
                <dt>{dgettext("sales", "Re-downloads")}</dt>
                <dd>{count(row.kpis.redownloads, @locale)}</dd>
              </div>
            <% else %>
              <div>
                <dt>{dgettext("sales", "Installs (users)")}</dt>
                <dd>{count(row.kpis.installs, @locale)}</dd>
              </div>
              <div>
                <dt>{dgettext("sales", "Uninstalls (users)")}</dt>
                <dd>{count(row.kpis.uninstalls, @locale)}</dd>
              </div>
              <div>
                <dt>{dgettext("sales", "Device installs")}</dt>
                <dd>{count(row.kpis.device_installs, @locale)}</dd>
              </div>
            <% end %>
            <div>
              <dt>{dgettext("sales", "Units sold")}</dt>
              <dd>{count(row.sales.units_sold, @locale)}</dd>
            </div>
            <div>
              <dt>{dgettext("sales", "Paid apps")}</dt>
              <dd>{count(row.sales.paid_app_units, @locale)}</dd>
            </div>
            <div>
              <dt>{dgettext("sales", "In-app purchases")}</dt>
              <dd>{count(row.sales.iap_units, @locale)}</dd>
            </div>
            <div>
              <dt>{dgettext("sales", "New subscriptions")}</dt>
              <dd>{count(row.sales.subscriptions_new, @locale)}</dd>
            </div>
            <div>
              <dt>{dgettext("sales", "Subscription renewals")}</dt>
              <dd>{count(row.sales.subscriptions_renew, @locale)}</dd>
            </div>
            <div>
              <dt>{dgettext("sales", "Refunds")}</dt>
              <dd>{count(row.sales.refund_units, @locale)}</dd>
            </div>
            <div>
              <dt>{dgettext("sales", "Transactions")}</dt>
              <dd>{count(row.sales.transactions, @locale)}</dd>
            </div>
          </dl>
          <div :if={@financial and Map.has_key?(row, :customer_billing)} class="sxStoreMoney">
            <h4>{dgettext("sales", "Customer billing (incl. taxes)")}</h4>
            <.money_chips money={row.customer_billing} locale={@locale} />
            <h4>{dgettext("sales", "Proceeds")}</h4>
            <%= if row.store == "apple" do %>
              <.money_chips money={row.proceeds} locale={@locale} />
            <% else %>
              <p class="muted">{dgettext("sales", "Not reported by Google Play (unknown, not 0)")}</p>
              <h4>{dgettext("sales", "Earnings report lines in the period")}</h4>
              <.earnings_lines earnings={row.earnings} locale={@locale} />
            <% end %>
          </div>
          <p :if={row.availability.status in [:stale, :partial, :empty] and row.availability.note} class="muted sxAppNote">
            {text(row.availability.note, @locale)}
          </p>
          <p :if={row.availability.data_through} class="muted sxAppNote">
            {dgettext("sales", "Data through %{date}", date: Format.date(row.availability.data_through, @locale))}
          </p>
        </article>
      </div>
      <p class="muted sxBannerNote">{definition_text(:stores)}</p>
      <p :if={@financial} class="muted sxBannerNote">{definition_text(:google_billing)}</p>
    </section>
    """
  end

  defp store_tone(:ok), do: "good"
  defp store_tone(:partial), do: "info"
  defp store_tone(:stale), do: "warn"
  defp store_tone(_), do: ""

  attr :earnings, :any, default: nil
  attr :locale, :string, required: true

  # Google earnings lines of the period by merchant currency and transaction type, signs as reported, no net amount.
  defp earnings_lines(assigns) do
    ~H"""
    <span :if={@earnings in [nil, %{}]} class="muted">{dash()}</span>
    <div :for={{currency, types} <- Enum.sort(@earnings || %{})} class="sxEarnings">
      <span class="sxChipCur">{currency}</span>
      <ul class="sxChips">
        <li :for={{type, amount} <- Enum.sort(types)}>
          <span class="sxChipCur">{type}</span>
          <span class="sxChipVal">{money(amount, @locale, currency)}</span>
        </li>
      </ul>
    </div>
    <p :if={@earnings not in [nil, %{}]} class="muted">
      {dgettext("sales", "Signs as in the report; no net amount is calculated.")}
    </p>
    """
  end

  # ------------------------------------------------------------------------------------------------ series

  attr :ov, :map, required: true
  attr :locale, :string, required: true
  attr :financial, :boolean, required: true
  attr :id, :string, default: "series"

  @doc "Downloads and units over time (one chart), proceeds per currency (one small chart each)."
  def series_section(assigns) do
    ov = assigns.ov
    compare? = ov.filters.compare != :none and ov.previous_series != []
    prev = fn key -> if compare?, do: Enum.map(ov.previous_series, &Map.get(&1, key)) end
    stores = Enum.map(Map.get(ov, :stores, []), & &1.store)
    google? = google?(stores)
    apple? = stores == [] or "apple" in stores

    # Per-store measures keep the colour of their store; the combined units sold use a neutral colour.
    series =
      [
        apple? &&
          %{
            key: "downloads",
            label: if(google?, do: dgettext("sales", "Downloads (App Store)"), else: dgettext("sales", "Downloads")),
            color: store_color("apple"),
            format: :int,
            values: Enum.map(ov.series, & &1.downloads),
            previous: prev.(:downloads)
          },
        google? &&
          %{
            key: "installs",
            label: dgettext("sales", "Installs (Google Play)"),
            color: store_color("google_play"),
            format: :int,
            values: Enum.map(ov.series, & &1.installs),
            previous: prev.(:installs)
          },
        %{
          key: "units",
          label: if(google?, do: dgettext("sales", "Units sold (all stores)"), else: dgettext("sales", "Units sold")),
          color: combined_color(),
          format: :int,
          values: Enum.map(ov.series, & &1.units_sold),
          previous: prev.(:units_sold)
        }
      ]
      |> Enum.filter(& &1)

    assigns =
      assign(assigns,
        buckets: ov.series,
        granularity: ov.filters.granularity,
        series: series,
        google?: google?,
        apple?: apple?,
        currencies: if(assigns.financial, do: ov.currencies, else: []),
        # Apple proceeds exist only in the currencies Apple reports; a Google-only currency has no proceeds chart
        # (it would be a line of zeros for an unknown amount).
        proceeds_currencies:
          cond do
            not assigns.financial ->
              []

            not google? ->
              ov.currencies

            true ->
              Enum.filter(ov.currencies, fn cur -> Enum.any?(ov.series, &(Map.get(&1, :proceeds) || %{})[cur]) end)
          end,
        previous_label: if(compare?, do: dgettext("sales", "Comparison period")),
        compare?: compare?
      )

    ~H"""
    <section aria-labelledby={"#{@id}-title"} class="sxSection">
      <.section_head
        id={"#{@id}-title"}
        title={dgettext("sales", "Over time")}
        description={
          if @google?,
            do:
              dgettext(
                "sales",
                "Per %{unit}. App Store: Pacific report days; Google Play: UTC order days and install days of the report.",
                unit: String.downcase(granularity_name(@granularity))
              ),
            else:
              dgettext("sales", "Per %{unit}, Apple report days (PT).",
                unit: String.downcase(granularity_name(@granularity))
              )
        }
      />
      <div class="sxCard">
        <.chart
          id={"#{@id}-main"}
          title={
            if @google?,
              do: dgettext("sales", "Downloads, installs and units sold"),
              else: dgettext("sales", "Downloads and units sold")
          }
          buckets={@buckets}
          series={@series}
          granularity={@granularity}
          locale={@locale}
          previous_label={@previous_label}
        />
      </div>
      <div :if={@currencies != []} class="sxGrid2">
        <div :for={currency <- @proceeds_currencies} :if={@apple?} class="sxCard">
          <.chart
            id={"#{@id}-proceeds-#{currency}"}
            title={
              if @google?,
                do: dgettext("sales", "Proceeds (App Store) in %{currency}", currency: currency),
                else: dgettext("sales", "Proceeds in %{currency}", currency: currency)
            }
            buckets={@buckets}
            granularity={@granularity}
            locale={@locale}
            height={140}
            previous_label={@previous_label}
            series={[
              %{
                key: "proceeds-#{currency}",
                label: dgettext("sales", "Proceeds"),
                color: if(@google?, do: store_color("apple"), else: 3),
                format: {:money, currency},
                values: money_values(@ov.series, :proceeds, currency),
                previous: @compare? && money_values(@ov.previous_series, :proceeds, currency)
              }
            ]}
          />
        </div>
        <div :for={currency <- @currencies} :if={@google?} class="sxCard">
          <.chart
            id={"#{@id}-billing-#{currency}"}
            title={dgettext("sales", "Customer billing, all stores, in %{currency}", currency: currency)}
            buckets={@buckets}
            granularity={@granularity}
            locale={@locale}
            height={140}
            previous_label={@previous_label}
            series={[
              %{
                key: "billing-#{currency}",
                label: dgettext("sales", "Customer billing (incl. taxes)"),
                color: 7,
                format: {:money, currency},
                values: money_values(@ov.series, :revenue, currency),
                previous: @compare? && money_values(@ov.previous_series, :revenue, currency)
              }
            ]}
          />
        </div>
      </div>
    </section>
    """
  end

  @doc "Values of one currency from a list of buckets (`0` when the bucket has money data without that currency)."
  def money_values(buckets, key, currency) do
    Enum.map(buckets, fn bucket ->
      case Map.get(bucket, key) do
        nil -> nil
        money -> Map.get(money, currency, Decimal.new(0))
      end
    end)
  end

  # ------------------------------------------------------------------------------------------------ apps

  attr :rows, :list, required: true
  attr :locale, :string, required: true
  attr :financial, :boolean, required: true
  attr :query, :map, default: %{}
  attr :view, :string, default: "cards", doc: "`cards` or `table`"
  attr :sort, :string, default: nil, doc: "`arrange_apps/4` order; `nil` keeps the given order"
  attr :top, :integer, default: 0, doc: "show at most this many apps (`0`: all)"
  attr :currency, :string, default: nil, doc: "currency of the revenue order"

  @doc """
  The apps of the selection, as cards (downloads, change, sparkline, units, proceeds chips) or as a compact table;
  every app names its platforms (iOS, macOS, …) and, with Google Play, its stores.
  """
  def apps_section(assigns) do
    {rows, left_out} =
      if assigns.sort,
        do: arrange_apps(assigns.rows, assigns.sort, assigns.top, assigns.currency),
        else: {assigns.rows, 0}

    assigns =
      assign(assigns,
        rows: rows,
        left_out: left_out,
        any_google?: Enum.any?(assigns.rows, &google?(Map.get(&1, :stores, []))),
        any_apple?: Enum.any?(assigns.rows, &apple_row?/1),
        show_money: assigns.financial and Enum.any?(assigns.rows, &Map.has_key?(&1.kpis, :proceeds))
      )

    ~H"""
    <section aria-labelledby="apps-title" class="sxSection" id="sales-apps">
      <.section_head
        id="apps-title"
        title={dgettext("sales", "Apps")}
        description={dgettext("sales", "Downloads per app with the change against the comparison period.")}
      />
      <.ix_empty :if={@rows == []} compact title={dgettext("sales", "No apps in this selection")} />
      <div :if={@rows != [] and @view == "table"} class="sxCard flush" data-apps-view="table">
        <div class="tableWrap sxTableWrap">
          <table class="compact">
            <caption class="srOnly">{dgettext("sales", "Apps")}</caption>
            <thead>
              <tr>
                <th scope="col">{dgettext("sales", "App")}</th>
                <th scope="col">{dgettext("sales", "Platforms")}</th>
                <th :if={@any_apple?} scope="col" class="num">{dgettext("sales", "Downloads")}</th>
                <th :if={@any_apple?} scope="col" class="num">{dgettext("sales", "Change")}</th>
                <th :if={@any_google?} scope="col" class="num">{dgettext("sales", "Installs (Google Play)")}</th>
                <th scope="col" class="num">{dgettext("sales", "Units sold")}</th>
                <th :if={@show_money} scope="col">{dgettext("sales", "Proceeds")}</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={row <- @rows} data-app-row={row.app.id}>
                <th scope="row">
                  <.link navigate={State.href("/sales/apps/#{row.app.id}", @query)}>{row.app.name}</.link>
                </th>
                <td><.app_tags row={row} /></td>
                <td :if={@any_apple?} class="num">{count(row.kpis.downloads, @locale)}</td>
                <td :if={@any_apple?} class="num">
                  <.change_delta :if={row.delta} change={row.delta[:downloads]} locale={@locale} />
                </td>
                <td :if={@any_google?} class="num">{count(row.kpis[:installs], @locale)}</td>
                <td class="num">{count(row.kpis.units_sold, @locale)}</td>
                <td :if={@show_money}><.money_chips money={row.kpis[:proceeds]} locale={@locale} /></td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
      <div :if={@rows != [] and @view != "table"} class="sxAppGrid">
        <article :for={row <- @rows} class="sxCard sxAppCard" data-app-card={row.app.id}>
          <h3>
            <.link navigate={State.href("/sales/apps/#{row.app.id}", @query)}>{row.app.name}</.link>
          </h3>
          <p :if={Map.get(row, :platforms, []) != [] or google?(Map.get(row, :stores, []))} class="sxAppStores">
            <.app_tags row={row} />
          </p>
          <div :if={apple_row?(row)} class="sxAppFigure">
            <strong class="sxBig">{count(row.kpis.downloads, @locale)}</strong>
            <span class="muted">
              {if google?(Map.get(row, :stores, [])),
                do: dgettext("sales", "Downloads (App Store)"),
                else: dgettext("sales", "Downloads")}
            </span>
            <.change_delta :if={row.delta} change={row.delta[:downloads]} locale={@locale} />
          </div>
          <.sparkline
            :if={apple_row?(row)}
            values={Enum.map(apple_sparkline(row), &to_number/1)}
            label={dgettext("sales", "Downloads of %{app} over the period", app: row.app.name)}
          />
          <div :if={google?(Map.get(row, :stores, []))} class="sxAppFigure" data-installs>
            <strong class="sxBig">{count(row.kpis.installs, @locale)}</strong>
            <span class="muted">{dgettext("sales", "Installs (Google Play)")}</span>
            <.change_delta :if={row.delta} change={row.delta[:installs]} locale={@locale} />
          </div>
          <.sparkline
            :if={google?(Map.get(row, :stores, []))}
            values={Enum.map(Map.get(Map.get(row, :sparklines, %{}), "google_play", []), &to_number/1)}
            label={dgettext("sales", "Installs of %{app} over the period", app: row.app.name)}
          />
          <dl class="sxMiniFacts">
            <div>
              <dt>{dgettext("sales", "Units sold")}</dt>
              <dd>{count(row.kpis.units_sold, @locale)}</dd>
            </div>
            <div :if={@financial and Map.has_key?(row.kpis, :proceeds)}>
              <dt>{dgettext("sales", "Proceeds")}</dt>
              <dd><.money_chips money={row.kpis[:proceeds]} locale={@locale} /></dd>
            </div>
          </dl>
          <p :if={row.availability[:status] in [:empty, :no_source, :stale]} class="sxAppNote">
            {text(row.availability[:note], @locale) |> note_or(row.availability[:status])}
          </p>
        </article>
      </div>
      <p :if={@left_out > 0} class="sxFootnote" data-apps-left-out>
        {if @left_out == 1,
          do: dgettext("sales", "1 more app is not shown."),
          else: dgettext("sales", "%{count} more apps are not shown.", count: @left_out)}
      </p>
    </section>
    """
  end

  attr :row, :map, required: true

  # Platforms of an app (iOS, macOS, tvOS, visionOS, Android) and, when Google Play is involved, its stores.
  defp app_tags(assigns) do
    stores = Map.get(assigns.row, :stores, [])
    platforms = Map.get(assigns.row, :platforms, [])

    assigns =
      assign(assigns,
        platforms: platforms,
        stores: if(length(stores) > 1 or google?(stores), do: stores, else: [])
      )

    ~H"""
    <span class="sxAppTags">
      <span
        :for={platform <- @platforms}
        class="sxPlatformBadge"
        data-platform={platform}
        title={dgettext("sales", "Platform")}
      >
        {platform_name(platform)}
      </span>
      <.store_badge :for={store <- @stores} store={store} />
      <span :if={@platforms == [] and @stores == []} class="muted">{dash()}</span>
    </span>
    """
  end

  @doc """
  Orders and limits the app rows of the apps block: `sort` `"downloads"` (Apple downloads, else Google installs),
  `"revenue"` (money in `currency`, or the currency most apps have; never converted or added across currencies),
  `"change"` (relative change of downloads/installs) or `"name"`; `top` `0` keeps every row. Returns
  `{rows, left_out}`.
  """
  @spec arrange_apps([map()], String.t(), non_neg_integer(), String.t() | nil) :: {[map()], non_neg_integer()}
  def arrange_apps(rows, sort, top, currency \\ nil) do
    currency = currency || main_currency(rows)

    sorted =
      case sort do
        "name" -> Enum.sort_by(rows, &String.downcase(&1.app.name))
        "revenue" -> Enum.sort_by(rows, &{-money_value(&1.kpis, currency), String.downcase(&1.app.name)})
        "change" -> Enum.sort_by(rows, &{-change_value(&1), String.downcase(&1.app.name)})
        _ -> Enum.sort_by(rows, &{-reach_value(&1.kpis), String.downcase(&1.app.name)})
      end

    limit(sorted, top)
  end

  @doc "Orders and limits the product rows (`sort`: `downloads`, `units`, `revenue`, `name`). `{rows, left_out}`."
  @spec arrange_products([map()], String.t(), pos_integer(), String.t() | nil) :: {[map()], non_neg_integer()}
  def arrange_products(rows, sort, top, currency \\ nil) do
    currency = currency || main_currency(rows, :proceeds)
    title = fn row -> String.downcase(row.title || row.sku || "") end

    sorted =
      case sort do
        "name" -> Enum.sort_by(rows, title)
        "units" -> Enum.sort_by(rows, &{-(&1.units_sold || 0), title.(&1)})
        "revenue" -> Enum.sort_by(rows, &{-money_value(&1, currency, :proceeds), title.(&1)})
        _ -> rows
      end

    limit(sorted, top)
  end

  defp limit(rows, top) when is_integer(top) and top > 0 and length(rows) > top,
    do: {Enum.take(rows, top), length(rows) - top}

  defp limit(rows, _top), do: {rows, 0}

  defp reach_value(kpis), do: kpis[:downloads] || kpis[:installs] || -1

  defp change_value(%{delta: delta, kpis: kpis}) when is_map(delta) do
    key = if kpis[:downloads], do: :downloads, else: :installs

    case delta[key] do
      %{pct: pct} when is_number(pct) -> pct
      _ -> -1.0e12
    end
  end

  defp change_value(_row), do: -1.0e12

  defp money_value(map, currency, key \\ nil) do
    money = if key, do: map[key], else: map[:revenue] || map[:proceeds]

    case money && currency && Map.get(money, currency) do
      %Decimal{} = amount -> Decimal.to_float(amount)
      _ -> -1.0e12
    end
  end

  defp main_currency(rows, key \\ nil) do
    rows
    |> Enum.flat_map(fn row ->
      map = Map.get(row, :kpis, row)
      money = if key, do: map[key], else: map[:revenue] || map[:proceeds]
      Map.keys(money || %{})
    end)
    |> Enum.frequencies()
    |> Enum.max_by(fn {_currency, n} -> n end, fn -> {nil, 0} end)
    |> elem(0)
  end

  # An app card shows the Apple figure unless the app is Google-only.
  defp apple_row?(row), do: Map.get(row, :stores, []) in [[], ["apple"]] or "apple" in Map.get(row, :stores, [])

  defp apple_sparkline(row) do
    case Map.get(row, :sparklines, %{}) do
      %{"apple" => values} -> values
      _ -> row.sparkline
    end
  end

  defp note_or("—", :empty), do: dgettext("sales", "No sales rows in this period.")
  defp note_or("—", :stale), do: dgettext("sales", "Data not up to date.")
  defp note_or("—", _), do: dgettext("sales", "No data yet.")
  defp note_or(note, _), do: note

  # ------------------------------------------------------------------------------------------------ breakdowns

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :caption, :string, required: true
  attr :rows, :list, required: true
  attr :name_key, :atom, required: true
  attr :name_fun, :any, default: nil
  attr :locale, :string, required: true
  attr :financial, :boolean, required: true
  attr :limit, :integer, default: 12

  @doc "Bars for the largest rows plus the full table (accessible without the bars)."
  def breakdown(assigns) do
    rows = assigns.rows
    name = assigns.name_fun || (&to_string/1)
    max = rows |> Enum.map(& &1.downloads) |> Enum.filter(&is_number/1) |> Enum.max(fn -> nil end)

    bars =
      for row <- rows do
        %{
          key: Map.get(row, assigns.name_key),
          label: name.(Map.get(row, assigns.name_key)),
          display: count(row.downloads, assigns.locale),
          share: bar_share(row.downloads, max),
          sub: if(row.share_of_downloads, do: ratio(row.share_of_downloads, assigns.locale))
        }
      end

    assigns =
      assign(assigns,
        bars: bars,
        name: name,
        show_analytics: Enum.any?(rows, &(is_number(&1.impressions) or is_number(&1.page_views))),
        show_installs: Enum.any?(rows, &is_number(Map.get(&1, :installs))),
        show_money: assigns.financial and Enum.any?(rows, &Map.has_key?(&1, :proceeds)),
        head: Enum.take(rows, assigns.limit),
        rest: Enum.drop(rows, assigns.limit)
      )

    ~H"""
    <div class="sxCard sxBreakdown" id={@id}>
      <h3 class="sxChartTitle">{@title}</h3>
      <p :if={@rows == []} class="sxChartEmpty">{dgettext("sales", "No data in this period.")}</p>
      <.bar_rows :if={@rows != []} id={"#{@id}-bars"} title={@title} rows={@bars} limit={8} />
      <div :if={@rows != []} class="tableWrap sxTableWrap">
        <table class="compact">
          <caption class="srOnly">{@caption}</caption>
          <thead>
            <tr>
              <th scope="col">{@caption}</th>
              <th scope="col" class="num">
                {if @show_installs, do: dgettext("sales", "Downloads (App Store)"), else: dgettext("sales", "Downloads")}
              </th>
              <th :if={@show_installs} scope="col" class="num">{dgettext("sales", "Installs (Google Play)")}</th>
              <th scope="col" class="num">{dgettext("sales", "Share")}</th>
              <th scope="col" class="num">{dgettext("sales", "Units sold")}</th>
              <th :if={@show_analytics} scope="col" class="num">{dgettext("sales", "Impressions")}</th>
              <th :if={@show_analytics} scope="col" class="num">{dgettext("sales", "Page views")}</th>
              <th :if={@show_money} scope="col">{dgettext("sales", "Proceeds")}</th>
            </tr>
          </thead>
          <tbody>
            <.breakdown_row
              :for={row <- @head}
              row={row}
              name={@name.(Map.get(row, @name_key))}
              locale={@locale}
              show_analytics={@show_analytics}
              show_installs={@show_installs}
              show_money={@show_money}
            />
          </tbody>
        </table>
        <details :if={@rest != []} class="sxMore">
          <summary>{dgettext("sales", "Show %{count} more", count: length(@rest))}</summary>
          <table class="compact">
            <caption class="srOnly">{@caption} ({dgettext("sales", "continued")})</caption>
            <tbody>
              <.breakdown_row
                :for={row <- @rest}
                row={row}
                name={@name.(Map.get(row, @name_key))}
                locale={@locale}
                show_analytics={@show_analytics}
                show_installs={@show_installs}
                show_money={@show_money}
              />
            </tbody>
          </table>
        </details>
      </div>
    </div>
    """
  end

  attr :row, :map, required: true
  attr :name, :string, required: true
  attr :locale, :string, required: true
  attr :show_analytics, :boolean, required: true
  attr :show_installs, :boolean, default: false
  attr :show_money, :boolean, required: true

  defp breakdown_row(assigns) do
    ~H"""
    <tr>
      <th scope="row">
        {@name}
        <.store_badge :if={@show_installs and google?(Map.get(@row, :stores))} store="google_play" />
      </th>
      <td class="num">{count(@row.downloads, @locale)}</td>
      <td :if={@show_installs} class="num">{count(Map.get(@row, :installs), @locale)}</td>
      <td class="num">{ratio(@row.share_of_downloads, @locale)}</td>
      <td class="num">{count(@row.units_sold, @locale)}</td>
      <td :if={@show_analytics} class="num">{count(@row.impressions, @locale)}</td>
      <td :if={@show_analytics} class="num">{count(@row.page_views, @locale)}</td>
      <td :if={@show_money}><.money_chips money={@row[:proceeds]} locale={@locale} /></td>
    </tr>
    """
  end

  attr :countries, :list, required: true
  attr :platforms, :list, required: true
  attr :locale, :string, required: true
  attr :financial, :boolean, required: true

  def breakdown_section(assigns) do
    ~H"""
    <section aria-labelledby="breakdown-title" class="sxSection" id="sales-breakdown">
      <.section_head
        id="breakdown-title"
        title={dgettext("sales", "Countries and platforms")}
        description={dgettext("sales", "Share of downloads. Country codes follow ISO 3166.")}
      />
      <div class="sxGrid2">
        <.breakdown
          id="breakdown-countries"
          title={dgettext("sales", "By country")}
          caption={dgettext("sales", "Country")}
          rows={@countries}
          name_key={:country}
          locale={@locale}
          financial={@financial}
        />
        <.breakdown
          id="breakdown-platforms"
          title={dgettext("sales", "By platform")}
          caption={dgettext("sales", "Platform")}
          rows={@platforms}
          name_key={:platform}
          name_fun={&platform_name/1}
          locale={@locale}
          financial={@financial}
        />
      </div>
    </section>
    """
  end

  # ------------------------------------------------------------------------------------------------ products

  attr :rows, :list, required: true
  attr :locale, :string, required: true
  attr :financial, :boolean, required: true
  attr :query, :map, default: %{}
  attr :sort, :string, default: "downloads", doc: "`arrange_products/4` order"
  attr :top, :integer, default: 50, doc: "show at most this many products"
  attr :currency, :string, default: nil, doc: "currency of the revenue order"

  def products_section(assigns) do
    {rows, left_out} = arrange_products(assigns.rows, assigns.sort, assigns.top, assigns.currency)

    assigns =
      assign(assigns,
        rows: rows,
        left_out: left_out,
        show_money: assigns.financial and Enum.any?(assigns.rows, &Map.has_key?(&1, :proceeds)),
        multi_store?: Enum.any?(assigns.rows, &(Map.get(&1, :store) == "google_play"))
      )

    ~H"""
    <section aria-labelledby="products-title" class="sxSection" id="sales-products">
      <.section_head
        id="products-title"
        title={dgettext("sales", "Products")}
        description={
          if @multi_store?,
            do: dgettext("sales", "Apps, in-app purchases and subscriptions as reported by the stores (by SKU)."),
            else: dgettext("sales", "Apps, in-app purchases and subscriptions as reported by Apple (by SKU).")
        }
      />
      <.ix_empty :if={@rows == []} compact title={dgettext("sales", "No products in this period")} />
      <div :if={@rows != []} class="sxCard flush">
        <div class="tableWrap sxTableWrap">
          <table class="compact">
            <caption class="srOnly">{dgettext("sales", "Products")}</caption>
            <thead>
              <tr>
                <th scope="col">{dgettext("sales", "Product")}</th>
                <th scope="col">{dgettext("sales", "Type")}</th>
                <th :if={@multi_store?} scope="col">{dgettext("sales", "Store")}</th>
                <th scope="col">{dgettext("sales", "App")}</th>
                <th scope="col" class="num">{dgettext("sales", "Downloads")}</th>
                <th :if={@multi_store?} scope="col" class="num">{dgettext("sales", "Installs (Google Play)")}</th>
                <th scope="col" class="num">{dgettext("sales", "Units sold")}</th>
                <th scope="col" class="num">{dgettext("sales", "Transactions")}</th>
                <th :if={@show_money} scope="col">{dgettext("sales", "Proceeds")}</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={row <- @rows}>
                <th scope="row">
                  <span class="sxProductTitle">{row.title || row.sku}</span>
                  <small class="muted sxSku">{row.sku}</small>
                </th>
                <td><span class="badge">{kind_name(row.kind)}</span></td>
                <td :if={@multi_store?}><.store_badge store={Map.get(row, :store, "apple")} /></td>
                <td>
                  <.link :if={row.app} navigate={State.href("/sales/apps/#{row.app.id}", @query)}>{row.app.name}</.link>
                  <span :if={!row.app} class="muted" title={dgettext("sales", "Not assigned to an app")}>{dash()}</span>
                </td>
                <td class="num">{count(row.downloads, @locale)}</td>
                <td :if={@multi_store?} class="num">{count(Map.get(row, :installs), @locale)}</td>
                <td class="num">{count(row.units_sold, @locale)}</td>
                <td class="num">{count(row.transactions, @locale)}</td>
                <td :if={@show_money}><.money_chips money={row[:proceeds]} locale={@locale} /></td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
      <p :if={@left_out > 0} class="sxFootnote" data-products-left-out>
        {if @left_out == 1,
          do: dgettext("sales", "1 more product is not shown."),
          else: dgettext("sales", "%{count} more products are not shown.", count: @left_out)}
      </p>
    </section>
    """
  end

  # ------------------------------------------------------------------------------------------------ subscriptions

  attr :data, :map, required: true
  attr :locale, :string, required: true
  attr :compact, :boolean, default: false

  @doc "Subscription counts (events and active states). Counts only, no amounts."
  def subscriptions_section(assigns) do
    data = assigns.data
    totals = data.events.totals
    states = data.states

    event_names =
      totals
      |> Enum.sort_by(fn {name, value} -> {-abs(value), name} end)
      |> Enum.map(&elem(&1, 0))

    series_names = Enum.take(event_names, 4)
    buckets = data.events.series

    assigns =
      assign(assigns,
        totals: totals,
        states: states,
        event_names: event_names,
        buckets: buckets,
        granularity: data.filters.granularity,
        chart_series:
          for {name, i} <- Enum.with_index(series_names) do
            %{
              key: name,
              label: event_name(name),
              color: i + 1,
              format: :int,
              values: Enum.map(buckets, &Map.get(&1.counts, name))
            }
          end,
        state_rows: [
          {dgettext("sales", "Active (standard)"), states.active_standard},
          {dgettext("sales", "Active (introductory offer)"), states.active_intro},
          {dgettext("sales", "Active (promotional offer)"), states.active_promo},
          {dgettext("sales", "Billing retry"), states.billing_retry},
          {dgettext("sales", "Grace period"), states.grace_period},
          {dgettext("sales", "Subscribers"), states.subscribers}
        ]
      )

    ~H"""
    <section aria-labelledby="subs-title" class="sxSection" id="sales-subscriptions">
      <.section_head
        id="subs-title"
        title={dgettext("sales", "Subscriptions")}
        description={
          dgettext(
            "sales",
            "Counts from the Apple subscription reports (App Store only; Google Play new and renewed subscriptions are in the store comparison). No amounts here."
          )
        }
      />
      <.ix_empty
        :if={@event_names == [] and @states.as_of == nil}
        compact
        title={dgettext("sales", "No subscription data in this period")}
        body={
          dgettext(
            "sales",
            "Subscription reports are imported when the source has subscription reports enabled and the app sells subscriptions."
          )
        }
      />
      <.kpi_row :if={@event_names != []} label={dgettext("sales", "Subscription events")}>
        <.count_tile
          :for={name <- Enum.take(@event_names, 4)}
          id={"subs-event-#{slug(name)}"}
          label={event_name(name)}
          value={@totals[name]}
          locale={@locale}
        />
      </.kpi_row>
      <div :if={!@compact and @chart_series != []} class="sxCard">
        <.chart
          id="subs-chart"
          title={dgettext("sales", "Subscription events over time")}
          buckets={@buckets}
          series={@chart_series}
          granularity={@granularity}
          locale={@locale}
        />
      </div>
      <div :if={@states.as_of} class="sxCard">
        <h3 class="sxChartTitle">
          {dgettext("sales", "Active subscriptions on %{date}", date: Format.date(@states.as_of, @locale))}
        </h3>
        <dl class="sxFactGrid">
          <div :for={{label, value} <- @state_rows}>
            <dt>{label}</dt>
            <dd>{count(value, @locale)}</dd>
          </div>
        </dl>
      </div>
    </section>
    """
  end

  defp slug(name), do: name |> String.downcase() |> String.replace(~r/[^a-z0-9]+/, "-")

  # ------------------------------------------------------------------------------------------------ funnel

  attr :funnel, :map, required: true
  attr :locale, :string, required: true

  @doc "Impressions → page views → downloads with the exact formulas and Apple's definitions."
  def funnel_section(assigns) do
    f = assigns.funnel
    conv = f.conversion
    buckets = f.series
    granularity = f.filters.granularity
    locale = assigns.locale

    panel = fn key, label, color ->
      %{key: key, label: label, color: color, format: :int, values: Enum.map(buckets, &Map.get(&1, key))}
    end

    assigns =
      assign(assigns,
        conv: conv,
        buckets: buckets,
        granularity: granularity,
        available: Enum.any?([f.impressions, f.page_views, f.first_downloads], &is_number/1),
        panels: [
          panel.(:impressions, dgettext("sales", "Impressions"), 1),
          panel.(:page_views, dgettext("sales", "Product page views"), 2),
          panel.(:first_downloads, dgettext("sales", "First-time downloads"), 3)
        ],
        rate_series: [
          %{
            key: "view_rate",
            label: dgettext("sales", "Page views ÷ impressions"),
            color: 4,
            format: :rate,
            values: Enum.map(buckets, & &1.view_rate)
          },
          %{
            key: "download_rate",
            label: dgettext("sales", "First-time downloads ÷ page views"),
            color: 5,
            format: :rate,
            values: Enum.map(buckets, & &1.download_rate)
          }
        ],
        view_formula: text(conv.formulas.view_rate, locale),
        download_formula: text(conv.formulas.download_rate, locale),
        note: text(conv.note, locale)
      )

    ~H"""
    <section aria-labelledby="funnel-title" class="sxSection" id="sales-funnel">
      <.section_head
        id="funnel-title"
        title={dgettext("sales", "Funnel: impressions to downloads")}
        description={dgettext("sales", "From the Apple Analytics reports. The totals can differ from the Sales reports.")}
      />
      <.ix_empty
        :if={!@available}
        compact
        title={dgettext("sales", "No funnel data")}
        body={
          dgettext(
            "sales",
            "The funnel needs the Apple Analytics reports. An administrator has to request them once (settings, sales data). Apple delivers the first data after one or two days."
          )
        }
      />
      <div :if={@available} class="sxFunnel" role="list" aria-label={dgettext("sales", "Funnel steps")}>
        <div class="sxStep" role="listitem">
          <span class="sxStepLabel">{dgettext("sales", "Impressions")}<.definition
            term={:impressions}
            id="funnel-impressions"
            label={dgettext("sales", "Impressions")}
          /></span>
          <strong class="sxBig">{count(@funnel.impressions, @locale)}</strong>
        </div>
        <div class="sxStepRate" aria-hidden="true">
          <span>{ratio(@conv.view_rate, @locale)}</span>
        </div>
        <div class="sxStep" role="listitem">
          <span class="sxStepLabel">{dgettext("sales", "Product page views")}<.definition
            term={:page_views}
            id="funnel-views"
            label={dgettext("sales", "Product page views")}
          /></span>
          <strong class="sxBig">{count(@funnel.page_views, @locale)}</strong>
        </div>
        <div class="sxStepRate" aria-hidden="true">
          <span>{ratio(@conv.download_rate, @locale)}</span>
        </div>
        <div class="sxStep" role="listitem">
          <span class="sxStepLabel">{dgettext("sales", "First-time downloads")}<.definition
            term={:first_downloads}
            id="funnel-first"
            label={dgettext("sales", "First-time downloads")}
          /></span>
          <strong class="sxBig">{count(@funnel.first_downloads, @locale)}</strong>
          <small class="muted">{dgettext("sales", "Re-downloads: %{count}", count: count(@funnel.redownloads, @locale))}</small>
        </div>
      </div>
      <div :if={@available} class="sxCard sxFormulas">
        <h3 class="sxChartTitle">{dgettext("sales", "How the ratios are calculated")}</h3>
        <ul>
          <li>
            <strong>{dgettext("sales", "Page view rate")}:</strong> {ratio(@conv.view_rate, @locale)} — {@view_formula}
            <span :if={@conv.previous} class="muted">
              ({dgettext("sales", "previous period")}: {ratio(@conv.previous.view_rate, @locale)})
            </span>
          </li>
          <li>
            <strong>{dgettext("sales", "Download rate")}:</strong> {ratio(@conv.download_rate, @locale)} — {@download_formula}
            <span :if={@conv.previous} class="muted">
              ({dgettext("sales", "previous period")}: {ratio(@conv.previous.download_rate, @locale)})
            </span>
          </li>
        </ul>
        <p class="muted">{definition_text(:conversion)}</p>
        <p class="muted">{definition_text(:withheld)}</p>
        <p :if={@note != "—"} class="muted">{@note}</p>
      </div>
      <div :if={@available} class="sxGrid2">
        <div :for={panel <- @panels} class="sxCard">
          <.chart
            id={"funnel-#{panel.key}"}
            title={panel.label}
            buckets={@buckets}
            series={[panel]}
            granularity={@granularity}
            locale={@locale}
            height={120}
          />
        </div>
        <div class="sxCard">
          <.chart
            id="funnel-rates"
            title={dgettext("sales", "Ratios over time")}
            buckets={@buckets}
            series={@rate_series}
            granularity={@granularity}
            locale={@locale}
            height={120}
          />
        </div>
      </div>
      <div :if={@available and @funnel.by_country != []} class="sxCard flush">
        <div class="tableWrap sxTableWrap">
          <table class="compact">
            <caption class="srOnly">{dgettext("sales", "Funnel by country")}</caption>
            <thead>
              <tr>
                <th scope="col">{dgettext("sales", "Country")}</th>
                <th scope="col" class="num">{dgettext("sales", "Impressions")}</th>
                <th scope="col" class="num">{dgettext("sales", "Page views")}</th>
                <th scope="col" class="num">{dgettext("sales", "First-time downloads")}</th>
                <th scope="col" class="num">{dgettext("sales", "Page view rate")}</th>
                <th scope="col" class="num">{dgettext("sales", "Download rate")}</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={row <- Enum.take(@funnel.by_country, 25)}>
                <th scope="row">{row.country}</th>
                <td class="num">{count(row.impressions, @locale)}</td>
                <td class="num">{count(row.page_views, @locale)}</td>
                <td class="num">{count(row.first_downloads, @locale)}</td>
                <td class="num">{ratio(row.view_rate, @locale)}</td>
                <td class="num">{ratio(row.download_rate, @locale)}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
    </section>
    """
  end

  attr :funnel, :map, required: true
  attr :locale, :string, required: true

  @doc """
  Google Play install statistics: installs, uninstalls, device installs/updates and the active-device snapshot, with
  Google's own definitions and an explicit statement of what Google does not report (impressions, page views).
  """
  def google_installs_section(%{funnel: %{google: nil}} = assigns), do: ~H""

  def google_installs_section(assigns) do
    g = assigns.funnel.google
    delta = g.delta || %{}
    buckets = g.series

    assigns =
      assign(assigns,
        g: g,
        delta: delta,
        buckets: buckets,
        granularity: assigns.funnel.filters.granularity,
        available: Enum.any?([g.installs, g.uninstalls, g.device_installs], &is_number/1),
        note: text(g.note, assigns.locale),
        series: [
          %{
            key: "installs",
            label: dgettext("sales", "Installs (users)"),
            color: store_color("google_play"),
            format: :int,
            values: Enum.map(buckets, & &1.installs)
          },
          %{
            key: "uninstalls",
            label: dgettext("sales", "Uninstalls (users)"),
            color: 4,
            format: :int,
            values: Enum.map(buckets, & &1.uninstalls)
          }
        ],
        device_series: [
          %{
            key: "device_installs",
            label: dgettext("sales", "Device installs"),
            color: 3,
            format: :int,
            values: Enum.map(buckets, & &1.device_installs)
          },
          %{
            key: "device_updates",
            label: dgettext("sales", "Device updates"),
            color: 7,
            format: :int,
            values: Enum.map(buckets, & &1.device_updates)
          }
        ]
      )

    ~H"""
    <section aria-labelledby="google-installs-title" class="sxSection" id="sales-google-installs">
      <.section_head
        id="google-installs-title"
        title={dgettext("sales", "Installs (Google Play)")}
        description={dgettext("sales", "From the Google Play install statistics. Not comparable with App Store downloads.")}
      />
      <.availability_banner availability={@g.availability} locale={@locale} />
      <.ix_empty
        :if={!@available}
        compact
        title={dgettext("sales", "No install statistics")}
        body={text(@g.availability.note, @locale)}
      />
      <.kpi_row :if={@available} label={dgettext("sales", "Google Play installs")}>
        <.count_tile
          id="gp-installs"
          label={dgettext("sales", "Installs (users)")}
          term={:installs}
          value={@g.installs}
          change={@delta[:installs]}
          locale={@locale}
        />
        <.count_tile
          id="gp-uninstalls"
          label={dgettext("sales", "Uninstalls (users)")}
          term={:uninstalls}
          value={@g.uninstalls}
          change={@delta[:uninstalls]}
          positive_is_good={false}
          locale={@locale}
        />
        <.count_tile
          id="gp-device-installs"
          label={dgettext("sales", "Device installs")}
          term={:device_installs}
          value={@g.device_installs}
          change={@delta[:device_installs]}
          locale={@locale}
        />
        <.count_tile
          id="gp-device-updates"
          label={dgettext("sales", "Device updates")}
          value={@g.device_updates}
          locale={@locale}
        />
        <.count_tile
          :if={@g.active_devices}
          id="gp-active-devices"
          label={dgettext("sales", "Active devices (snapshot)")}
          term={:active_devices}
          value={@g.active_devices.count}
          locale={@locale}
        >
          <:foot>
            {if @g.active_devices.count,
              do: dgettext("sales", "As of %{date}", date: Format.date(@g.active_devices.as_of, @locale)),
              else: dgettext("sales", "Several apps with snapshots of different days: not added up")}
          </:foot>
        </.count_tile>
        <.count_tile id="gp-impressions" label={dgettext("sales", "Impressions")} value={nil} locale={@locale}>
          <:foot>{dgettext("sales", "Not reported by Google in these files")}</:foot>
        </.count_tile>
        <.count_tile id="gp-page-views" label={dgettext("sales", "Product page views")} value={nil} locale={@locale}>
          <:foot>{dgettext("sales", "Not reported by Google in these files")}</:foot>
        </.count_tile>
      </.kpi_row>
      <div :if={@available} class="sxGrid2">
        <div class="sxCard">
          <.chart
            id="gp-installs-chart"
            title={dgettext("sales", "Installs and uninstalls (users)")}
            buckets={@buckets}
            series={@series}
            granularity={@granularity}
            locale={@locale}
            height={140}
          />
        </div>
        <div class="sxCard">
          <.chart
            id="gp-devices-chart"
            title={dgettext("sales", "Device installs and updates")}
            buckets={@buckets}
            series={@device_series}
            granularity={@granularity}
            locale={@locale}
            height={140}
          />
        </div>
      </div>
      <p :if={@available} class="muted">{@note}</p>
      <div :if={@available and @g.by_country != []} class="sxCard flush">
        <div class="tableWrap sxTableWrap">
          <table class="compact">
            <caption class="srOnly">{dgettext("sales", "Installs by country (Google Play)")}</caption>
            <thead>
              <tr>
                <th scope="col">{dgettext("sales", "Country")}</th>
                <th scope="col" class="num">{dgettext("sales", "Installs (users)")}</th>
                <th scope="col" class="num">{dgettext("sales", "Uninstalls (users)")}</th>
                <th scope="col" class="num">{dgettext("sales", "Device installs")}</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={row <- Enum.take(@g.by_country, 25)}>
                <th scope="row">{row.country}</th>
                <td class="num">{count(row.installs, @locale)}</td>
                <td class="num">{count(row.uninstalls, @locale)}</td>
                <td class="num">{count(row.device_installs, @locale)}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
    </section>
    """
  end

  # ------------------------------------------------------------------------------------------------ combined

  attr :combined, :map, required: true
  attr :locale, :string, required: true
  attr :financial, :boolean, required: true

  @doc "Reviews and sales on one time axis, one panel per measure (separate axes, shared periods), release markers."
  def combined_section(assigns) do
    c = assigns.combined
    buckets = c.buckets
    granularity = c.filters.granularity
    locale = assigns.locale

    markers =
      for {bucket, i} <- Enum.with_index(buckets),
          release <- bucket.releases do
        %{index: i, label: release_label(release, locale)}
      end

    stores = c.releases |> Enum.map(&Map.get(&1, :store)) |> Enum.reject(&is_nil/1) |> Enum.uniq()
    installs? = Enum.any?(buckets, &is_number(Map.get(&1, :installs)))
    downloads? = Enum.any?(buckets, &is_number(Map.get(&1, :downloads))) or not installs?

    review_stores =
      buckets
      |> Enum.flat_map(&(&1 |> Map.get(:reviews_by_store, %{}) |> Map.keys()))
      |> Enum.uniq()
      |> Enum.sort()

    currencies =
      if assigns.financial do
        buckets
        |> Enum.flat_map(fn b -> Map.keys(Map.get(b, :proceeds) || %{}) end)
        |> Enum.uniq()
        |> Enum.sort()
      else
        []
      end

    assigns =
      assign(assigns,
        buckets: buckets,
        granularity: granularity,
        markers: markers,
        currencies: currencies,
        releases: c.releases,
        has_reviews: Enum.any?(buckets, &is_number(&1.review_count)),
        installs?: installs?,
        downloads?: downloads?,
        multi_store?: length(stores) > 1 or installs?,
        review_stores: review_stores,
        note: text(c.note, locale)
      )

    ~H"""
    <section aria-labelledby="combined-title" class="sxSection" id="sales-combined">
      <.section_head
        id="combined-title"
        title={dgettext("sales", "Reviews and sales")}
        description={dgettext("sales", "Events in the same period – not a statement about causes.")}
      />
      <.availability_banner availability={@combined.availability} locale={@locale} />
      <div class="sxCard sxCombined">
        <.chart
          id="combined-downloads"
          title={if @installs?, do: dgettext("sales", "Downloads and installs"), else: dgettext("sales", "Downloads")}
          buckets={@buckets}
          series={
            Enum.filter(
              [
                @downloads? &&
                  %{
                    key: "d",
                    label:
                      if(@installs?, do: dgettext("sales", "Downloads (App Store)"), else: dgettext("sales", "Downloads")),
                    color: store_color("apple"),
                    format: :int,
                    values: Enum.map(@buckets, & &1.downloads)
                  },
                @installs? &&
                  %{
                    key: "i",
                    label: dgettext("sales", "Installs (Google Play)"),
                    color: store_color("google_play"),
                    format: :int,
                    values: Enum.map(@buckets, &Map.get(&1, :installs))
                  }
              ],
              & &1
            )
          }
          granularity={@granularity}
          locale={@locale}
          markers={@markers}
          height={120}
        />
        <.chart
          :for={currency <- @currencies}
          id={"combined-proceeds-#{currency}"}
          title={dgettext("sales", "Proceeds in %{currency}", currency: currency)}
          buckets={@buckets}
          series={[
            %{
              key: "p",
              label: dgettext("sales", "Proceeds"),
              color: 3,
              format: {:money, currency},
              values: money_values(@buckets, :proceeds, currency)
            }
          ]}
          granularity={@granularity}
          locale={@locale}
          markers={@markers}
          height={100}
        />
        <.chart
          id="combined-reviews"
          title={dgettext("sales", "New reviews")}
          kind={:bars}
          buckets={@buckets}
          series={[
            %{
              key: "r",
              label: dgettext("sales", "Reviews"),
              color: 4,
              format: :int,
              values: Enum.map(@buckets, & &1.review_count)
            },
            %{
              key: "n",
              label: dgettext("sales", "Negative (1–2 stars)"),
              color: 8,
              format: :int,
              values: Enum.map(@buckets, & &1.negative_reviews)
            }
          ]}
          granularity={@granularity}
          locale={@locale}
          markers={@markers}
          height={110}
        />
        <.chart
          id="combined-rating"
          title={dgettext("sales", "Average rating of new reviews")}
          buckets={@buckets}
          series={
            if length(@review_stores) > 1 do
              for source <- @review_stores do
                %{
                  key: "a-#{source}",
                  label: dgettext("sales", "Average rating (%{store})", store: store_name(review_store(source))),
                  color: store_color(review_store(source)),
                  format: :rating,
                  values:
                    Enum.map(
                      @buckets,
                      &(&1 |> Map.get(:reviews_by_store, %{}) |> Map.get(source, %{}) |> Map.get(:avg_rating))
                    )
                }
              end
            else
              [
                %{
                  key: "a",
                  label: dgettext("sales", "Average rating"),
                  color: 5,
                  format: :rating,
                  values: Enum.map(@buckets, & &1.avg_rating)
                }
              ]
            end
          }
          granularity={@granularity}
          locale={@locale}
          markers={@markers}
          y_min={1}
          y_max={5}
          height={100}
        />
      </div>
      <p :if={!@has_reviews and @buckets != []} class="muted">
        {dgettext("sales", "No reviews were synced for this period; review figures are shown as —.")}
      </p>
      <p class="sxCorrelation"><.icon name="alert" size={14} /> {@note}</p>
      <div :if={@releases != []} class="sxCard">
        <h3 class="sxChartTitle">{dgettext("sales", "Releases in this period")}</h3>
        <p class="muted">
          {dgettext("sales", "Dates are when a version appeared in our store sync, not proof of the exact release time.")}
        </p>
        <ul class="sxReleaseList">
          <li :for={release <- @releases}>{release_label(release, @locale)}</li>
        </ul>
      </div>
    </section>
    """
  end

  defp release_label(release, locale) do
    platform = if release[:platform], do: " (#{Format.platform_label(release.platform)})", else: ""
    date = if release[:released_at], do: " · " <> Format.date(release.released_at, locale), else: ""
    store = if release[:store], do: " · #{store_name(release.store)}", else: ""
    "#{release[:app_name]} #{release.version}#{platform}#{store}#{date}"
  end

  defp review_store("google_play"), do: "google_play"
  defp review_store(_), do: "apple"

  # ------------------------------------------------------------------------------------------------ release impact

  attr :impacts, :list, required: true
  attr :locale, :string, required: true
  attr :financial, :boolean, required: true

  @doc "Before/after cards per release, with confidence and caveats."
  def releases_section(assigns) do
    ~H"""
    <section aria-labelledby="releases-title" class="sxSection" id="sales-releases">
      <.section_head
        id="releases-title"
        title={dgettext("sales", "Releases: before and after")}
        description={
          dgettext(
            "sales",
            "Figures of the weeks before and after a release. They coincide with a release; they are not attributed to it."
          )
        }
      />
      <.ix_empty
        :if={@impacts == []}
        compact
        title={dgettext("sales", "No releases to compare")}
        body={
          dgettext(
            "sales",
            "Releases appear here once the store sync has seen versions of this app and sales data exists around them."
          )
        }
      />
      <div class="sxReleaseGrid">
        <article :for={impact <- @impacts} class="sxCard sxRelease" id={"release-#{release_id(impact)}"}>
          <header>
            <h3>
              {dgettext("sales", "Version %{version}", version: impact.release.version)}
              <small :if={impact.release.platform} class="muted">{Format.platform_label(impact.release.platform)}</small>
              <.store_badge :if={Map.get(impact, :store)} store={impact.store} />
            </h3>
            <.confidence_pill confidence={impact.confidence} />
          </header>
          <p class="muted">
            {dgettext("sales", "Seen in the store sync on %{date}", date: Format.date(impact.release.released_at, @locale))} · {dgettext(
              "sales",
              "Before: %{before} · After: %{after}",
              before: range_label(impact.ranges.before, @locale),
              after: range_label(impact.ranges.after, @locale)
            )}
          </p>
          <div class="tableWrap sxTableWrap">
            <table class="compact">
              <caption class="srOnly">
                {dgettext("sales", "Before and after version %{version}", version: impact.release.version)}
              </caption>
              <thead>
                <tr>
                  <th scope="col">{dgettext("sales", "Measure")}</th>
                  <th scope="col" class="num">{dgettext("sales", "Before")}</th>
                  <th scope="col" class="num">{dgettext("sales", "After")}</th>
                  <th scope="col" class="num">{dgettext("sales", "Change")}</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={{key, label} <- impact_rows(impact)}>
                  <th scope="row">{label}</th>
                  <td class="num">{count(impact.before[key], @locale)}</td>
                  <td class="num">{count(impact.after[key], @locale)}</td>
                  <td class="num">
                    <.change_delta :if={impact.delta} change={impact.delta[key]} locale={@locale} /><span :if={
                      !impact.delta
                    }>{dash()}</span>
                  </td>
                </tr>
                <tr>
                  <th scope="row">{dgettext("sales", "New reviews")}</th>
                  <td class="num">{count(impact.reviews.before.count, @locale)}</td>
                  <td class="num">{count(impact.reviews.after.count, @locale)}</td>
                  <td class="num">{dash()}</td>
                </tr>
                <tr>
                  <th scope="row">{dgettext("sales", "Average rating")}</th>
                  <td class="num">{fmt(impact.reviews.before.avg_rating, :rating, @locale)}</td>
                  <td class="num">{fmt(impact.reviews.after.avg_rating, :rating, @locale)}</td>
                  <td class="num">{dash()}</td>
                </tr>
                <tr :if={@financial and Map.has_key?(impact.before, :proceeds)}>
                  <th scope="row">{dgettext("sales", "Proceeds")}</th>
                  <td><.money_chips money={impact.before[:proceeds]} locale={@locale} /></td>
                  <td><.money_chips money={impact.after[:proceeds]} locale={@locale} /></td>
                  <td class="num">{dash()}</td>
                </tr>
              </tbody>
            </table>
          </div>
          <.caveat_list caveats={impact.caveats} locale={@locale} />
        </article>
      </div>
    </section>
    """
  end

  defp release_id(impact), do: "#{impact.release.version}-#{impact.release.platform || "all"}" |> slug()

  # The primary measure depends on the store of the release: App Store downloads, Google Play installs (users).
  defp impact_rows(impact) do
    primary =
      case Map.get(impact, :primary_metric, :downloads) do
        :installs -> {:installs, dgettext("sales", "Installs (users, Google Play)")}
        _ -> {:downloads, dgettext("sales", "Downloads")}
      end

    [
      primary,
      {:units_sold, dgettext("sales", "Units sold")},
      {:transactions, dgettext("sales", "Transactions")}
    ]
  end

  # ------------------------------------------------------------------------------------------------ status

  attr :availability, :map, required: true
  attr :locale, :string, required: true
  attr :financial, :boolean, required: true
  attr :can_admin, :boolean, default: false

  @doc "Data availability and sync status card."
  def status_card(assigns) do
    a = assigns.availability
    measures = a[:measures] || %{}

    assigns =
      assign(assigns,
        status_label: status_label(a[:status]),
        store_rows: store_status_rows(a),
        measures:
          [
            {dgettext("sales", "Sales reports"), measures[:sales]},
            {dgettext("sales", "Analytics reports"), measures[:analytics]}
          ] ++
            if(Map.has_key?(measures, :installs) and (measures[:installs] || Map.has_key?(a, :stores)),
              do: [{dgettext("sales", "Install statistics (Google Play)"), measures[:installs]}],
              else: []
            ) ++
            [{dgettext("sales", "Subscription reports"), measures[:subscriptions]}] ++
            if(assigns.financial, do: [{dgettext("sales", "Finance reports"), measures[:finance]}], else: [])
      )

    ~H"""
    <section aria-labelledby="status-title" class="sxSection" id="sales-status">
      <.section_head id="status-title" title={dgettext("sales", "Data status")} />
      <div class="sxCard">
        <dl class="sxFactGrid">
          <div>
            <dt>{dgettext("sales", "Status")}</dt>
            <dd>{@status_label}</dd>
          </div>
          <div>
            <dt>{dgettext("sales", "Data through (PT)")}</dt>
            <dd>{Format.date(@availability[:data_through], @locale)}</dd>
          </div>
          <div>
            <dt>{dgettext("sales", "Last successful import")}</dt>
            <dd>{Format.date_time(@availability[:last_success_at], @locale)}</dd>
          </div>
          <div>
            <dt>{dgettext("sales", "Missing report days")}</dt>
            <dd>{length(@availability[:missing_days] || [])}</dd>
          </div>
          <div>
            <dt>{dgettext("sales", "Sources")}</dt>
            <dd>{@availability[:source_count] || 0}</dd>
          </div>
        </dl>
        <ul :if={@store_rows != []} class="sxStoreStatus" aria-label={dgettext("sales", "Status per store")}>
          <li :for={{store, st} <- @store_rows} data-store-status={store}>
            <.store_badge store={store} />
            <span>{status_label(st.status)}</span>
            <span class="muted">
              {dgettext("sales", "Data through %{date}", date: Format.date(st.data_through, @locale))}
            </span>
          </li>
        </ul>
        <ul class="sxMeasures" aria-label={dgettext("sales", "Available report types")}>
          <li :for={{label, present} <- @measures}>
            <span class={["badge dot", present && "good"]}>{label}: {if present,
              do: dgettext("sales", "available"),
              else: dgettext("sales", "not available")}</span>
          </li>
        </ul>
        <p :if={@can_admin}>
          <.link navigate="/stores">{dgettext("sales", "Manage sources and sync")}</.link>
        </p>
      </div>
    </section>
    """
  end

  # The per-store status list only exists where Google Play is involved (an App Store only workspace is unchanged).
  defp store_status_rows(availability) do
    stores = availability |> Map.get(:stores, %{}) |> Enum.sort_by(&elem(&1, 0))
    if google?(Enum.map(stores, &elem(&1, 0))), do: stores, else: []
  end

  defp status_label(:ok), do: dgettext("sales", "Complete")
  defp status_label(:partial), do: dgettext("sales", "Partly complete")
  defp status_label(:stale), do: dgettext("sales", "Not up to date")
  defp status_label(:empty), do: dgettext("sales", "No rows in this period")
  defp status_label(_), do: dgettext("sales", "No source connected")

  # ------------------------------------------------------------------------------------------------ definitions

  attr :financial, :boolean, required: true
  attr :stores, :list, default: []

  def definitions(assigns) do
    google? = google?(assigns.stores)

    terms =
      [:downloads, :units_sold, :transactions, :refunds] ++
        if(assigns.financial, do: [:proceeds, :revenue], else: []) ++
        [:impressions, :page_views, :conversion, :withheld] ++
        if(google?,
          do:
            [:installs, :uninstalls, :device_installs, :active_devices, :stores] ++
              if(assigns.financial, do: [:google_billing], else: []),
          else: []
        )

    assigns = assign(assigns, terms: terms, google?: google?)

    ~H"""
    <details class="sxDefinitions" id="sales-definitions" phx-mounted={JS.ignore_attributes(["open"])}>
      <summary>{dgettext("sales", "Definitions and notes")}</summary>
      <ul>
        <li :for={term <- @terms}>{definition_text(term)}</li>
        <li>{dgettext("sales", "Currencies are never converted: amounts are shown per currency.")}</li>
        <li>{dgettext("sales", "Apple report days are Pacific time days.")}</li>
        <li :if={@google?}>
          {dgettext(
            "sales",
            "Google Play: orders are dated by UTC day and come from one monthly file that Google updates daily; install statistics use the day of the report (time zone not verified). Free installs are not part of the sales report."
          )}
        </li>
      </ul>
    </details>
    """
  end
end
