defmodule ReviewRelayWeb.SalesLive.Payouts do
  @moduledoc """
  `/sales/payouts`: earnings per Apple **fiscal month** from the Finance reports, per region and currency, and - in a
  section of its own - the Google Play earnings report per **calendar month** and merchant currency. The two are never
  mixed: different calendars, different reports, no common total. Only for financial actors; everybody else sees an
  explanatory page without any figure or placeholder. Neither API exposes bank transfers, which the page says
  explicitly.
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.InsightsComponents, only: [section_head: 1]
  import ReviewRelayWeb.SalesComponents

  alias ReviewRelay.Sales.{Access, Metrics}
  alias ReviewRelayWeb.Format
  alias ReviewRelayWeb.SalesLive.{Sections, State}

  @impl true
  def mount(_params, _session, socket) do
    actor = socket.assigns.current_actor

    {:ok,
     assign(socket,
       page_title: dgettext("sales", "Payouts"),
       financial?: Access.financial?(actor),
       stores: Metrics.stores(actor),
       payouts: nil
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    actor = socket.assigns.current_actor

    if socket.assigns.financial? do
      # Finance data is not split by app: the app selector stays out of this page.
      filters = State.parse(Map.delete(params, "apps"), actor)

      {:noreply,
       socket
       |> assign(filters: filters)
       |> assign_async(:payouts, fn -> {:ok, %{payouts: Metrics.payouts(actor, filters)}} end, reset: false)}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_event("filter", params, socket) do
    if socket.assigns.financial? do
      query =
        State.form_query(params, socket.assigns.filters, socket.assigns.current_actor, apps: false, drop: ["apps"])

      {:noreply, push_patch(socket, to: State.href("/sales/payouts", query))}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def render(%{financial?: false} = assigns) do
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
          title={dgettext("sales", "Payouts")}
          back={%{href: "/sales", label: dgettext("sales", "Sales & revenue")}}
        />
        <.empty_state
          icon="security"
          title={dgettext("sales", "Only for authorised people")}
          text={
            dgettext(
              "sales",
              "Earnings and payout data are visible to administrators and to people an administrator has explicitly authorised. Ask an administrator for access if you need it."
            )
          }
        >
          <:action>
            <.link navigate="/sales" class="button">{dgettext("sales", "Back to sales")}</.link>
          </:action>
        </.empty_state>
      </div>
    </Layouts.app>
    """
  end

  def render(assigns) do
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
          title={dgettext("sales", "Payouts")}
          back={%{href: "/sales", label: dgettext("sales", "Sales & revenue")}}
          description={
            if "google_play" in @stores,
              do:
                dgettext(
                  "sales",
                  "Earnings per Apple fiscal month and per Google Play calendar month, in separate sections."
                ),
              else: dgettext("sales", "Earnings per Apple fiscal month from the Finance reports.")
          }
        >
          <:actions>
            <a
              class="button secondary sm"
              href={State.href("/api/sales/export", State.to_query(@filters, drop: ["apps"]), %{"kind" => "payouts"})}
              download
            >
              {Sections.export_label("payouts")} (CSV)
            </a>
          </:actions>
        </.page_header>

        <div class="notice info sxBanner" role="note">
          <strong>{dgettext("sales", "Earnings, not bank transfers")}</strong>
          <p>
            {dgettext(
              "sales",
              "These figures are the earnings Apple reports per fiscal month. Actual bank transfers are not available through Apple's API, so dates and amounts of payments can differ."
            )}
            <%= if "google_play" in @stores do %>
              {dgettext(
                "sales",
                "The same applies to Google Play: the earnings report lists transactions, not payments."
              )}
            <% end %>
          </p>
        </div>

        <.filter_bar
          id="payout-filters"
          filters={@filters}
          path="/sales/payouts"
          locale={@locale}
          fields={[:range, :store]}
          stores={@stores}
          drop={["apps"]}
          financial={true}
        />

        <.async_boundary :let={result} result={@payouts}>
          <%= case result do %>
            <% {:ok, payouts} -> %>
              <.payout_content payouts={payouts} locale={@locale} store={@filters.store} />
            <% {:error, _} -> %>
              <.empty_state
                icon="security"
                title={dgettext("sales", "Only for authorised people")}
                text={dgettext("sales", "Payout data is not available for your access.")}
              />
          <% end %>
        </.async_boundary>
      </div>
    </Layouts.app>
    """
  end

  attr :payouts, :map, required: true
  attr :locale, :string, required: true
  attr :store, :string, default: nil

  def payout_content(assigns) do
    google = Map.get(assigns.payouts, :google)

    assigns =
      assign(assigns,
        google: google,
        show_apple: assigns.store != "google_play",
        show_google: assigns.store != "apple" and not is_nil(google) and google.availability.status != :no_source
      )

    ~H"""
    <.payout_apple :if={@show_apple} payouts={@payouts} locale={@locale} multi={@show_google} />
    <.payout_google :if={@show_google} google={@google} locale={@locale} />
    <.empty_state
      :if={!@show_apple and !@show_google}
      icon="revenue"
      title={dgettext("sales", "No Google Play source")}
      text={dgettext("sales", "Connect a Google Play source in the sales data settings to see its earnings here.")}
    />
    """
  end

  attr :payouts, :map, required: true
  attr :locale, :string, required: true
  attr :multi, :boolean, default: false

  defp payout_apple(assigns) do
    ~H"""
    <h2 :if={@multi} class="sxPayoutHead"><.store_badge store="apple" /> {dgettext("sales", "Apple fiscal months")}</h2>
    <.availability_banner availability={@payouts.availability} locale={@locale} />
    <p class="muted">{text(@payouts.note, @locale)}</p>

    <.empty_state
      :if={@payouts.months == []}
      icon="revenue"
      title={dgettext("sales", "No fiscal months in this period")}
      text={
        dgettext(
          "sales",
          "Finance reports appear after Apple closes a fiscal month, about the first Friday of the following one. The source needs the Finance role and finance reports enabled."
        )
      }
    />

    <section :if={@payouts.months != []} class="sxSection" aria-labelledby="payout-months">
      <.section_head id="payout-months" title={dgettext("sales", "Fiscal months")} />
      <div class="sxCard flush">
        <div class="tableWrap sxTableWrap">
          <table class="compact" id="payout-table">
            <caption class="srOnly">{dgettext("sales", "Earnings per fiscal month")}</caption>
            <thead>
              <tr>
                <th scope="col">{dgettext("sales", "Fiscal month")}</th>
                <th scope="col">{dgettext("sales", "Report")}</th>
                <th scope="col">{dgettext("sales", "Regions")}</th>
                <th scope="col" class="num">{dgettext("sales", "Units")}</th>
                <th scope="col">{dgettext("sales", "Earnings")}</th>
                <th scope="col">{dgettext("sales", "Returns")}</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={month <- @payouts.months}>
                <th scope="row">{month.fiscal_month}</th>
                <td>
                  <span class={["badge dot", month.report_available && "good"]}>
                    {if month.report_available,
                      do: dgettext("sales", "available"),
                      else: dgettext("sales", "not published yet")}
                  </span>
                </td>
                <td>{if month.regions == [], do: dash(), else: Enum.join(month.regions, ", ")}</td>
                <td class="num">{count(month.quantity, @locale)}</td>
                <td><.money_chips money={month.earnings} locale={@locale} /></td>
                <td><.money_chips money={month.returns} locale={@locale} /></td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>

      <details
        :for={month <- @payouts.months}
        :if={month.report_available}
        class="sxCard sxMonth"
        id={"payout-#{month.fiscal_month}"}
      >
        <summary>{dgettext("sales", "Fiscal month %{month}: by app and country", month: month.fiscal_month)}</summary>
        <div class="sxGrid2">
          <div class="tableWrap sxTableWrap">
            <table class="compact">
              <caption class="srOnly">{dgettext("sales", "Earnings by app")} {month.fiscal_month}</caption>
              <thead>
                <tr>
                  <th scope="col">{dgettext("sales", "App")}</th>
                  <th scope="col" class="num">{dgettext("sales", "Units")}</th>
                  <th scope="col">{dgettext("sales", "Earnings")}</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={row <- month.by_app}>
                  <th scope="row">{(row.app && row.app.name) || row.title || dash()}</th>
                  <td class="num">{count(row.quantity, @locale)}</td>
                  <td><.money_chips money={row.earnings} locale={@locale} /></td>
                </tr>
              </tbody>
            </table>
          </div>
          <div class="tableWrap sxTableWrap">
            <table class="compact">
              <caption class="srOnly">{dgettext("sales", "Earnings by country")} {month.fiscal_month}</caption>
              <thead>
                <tr>
                  <th scope="col">{dgettext("sales", "Country")}</th>
                  <th scope="col" class="num">{dgettext("sales", "Units")}</th>
                  <th scope="col">{dgettext("sales", "Earnings")}</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={row <- month.by_country}>
                  <th scope="row">{row.country}</th>
                  <td class="num">{count(row.quantity, @locale)}</td>
                  <td><.money_chips money={row.earnings} locale={@locale} /></td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>
      </details>
    </section>
    <%!-- finance availability has no report-day coverage (data_through is always nil): only the last import --%>
    <p :if={@payouts.availability[:last_success_at]} class="sxFootnote">
      {dgettext("sales", "Last successful import %{when}",
        when: Format.relative(@payouts.availability[:last_success_at], @locale)
      )}
    </p>
    """
  end

  attr :google, :map, required: true
  attr :locale, :string, required: true

  # Google Play earnings per calendar month and merchant currency, by transaction type as reported. No net amount.
  defp payout_google(assigns) do
    ~H"""
    <section class="sxSection" aria-labelledby="payout-google-title" id="payout-google">
      <h2 class="sxPayoutHead" id="payout-google-title">
        <.store_badge store="google_play" /> {dgettext("sales", "Google Play: earnings per calendar month")}
      </h2>
      <p class="sxPayoutNote" data-google-calculated>
        <strong>{dgettext("sales", "Calculated from the Google earnings report")}</strong> – {text(@google.note, @locale)}
      </p>
      <.availability_banner availability={@google.availability} locale={@locale} />
      <div class="sxCard flush">
        <div class="tableWrap sxTableWrap">
          <table class="compact" id="payout-google-table">
            <caption class="srOnly">{dgettext("sales", "Google Play earnings per calendar month")}</caption>
            <thead>
              <tr>
                <th scope="col">{dgettext("sales", "Calendar month")}</th>
                <th scope="col">{dgettext("sales", "Report")}</th>
                <th scope="col">{dgettext("sales", "Merchant currency")}</th>
                <th scope="col">{dgettext("sales", "Lines by transaction type (sign as reported)")}</th>
              </tr>
            </thead>
            <tbody>
              <%= for month <- @google.months do %>
                <tr :if={!month.report_available}>
                  <th scope="row">{month.month}</th>
                  <td>
                    <span class="badge dot">{dgettext("sales", "not published yet")}</span>
                  </td>
                  <td>{dash()}</td>
                  <td>{dash()}</td>
                </tr>
                <tr :for={c <- month.currencies} :if={month.report_available} data-google-month={month.month}>
                  <th scope="row">{month.month}</th>
                  <td><span class="badge dot good">{dgettext("sales", "available")}</span></td>
                  <td><span class="sxChipCur">{c.currency}</span></td>
                  <td>
                    <ul class="sxChips">
                      <li :for={t <- c.types}>
                        <span class="sxChipCur">{t.type}</span>
                        <span class="sxChipVal">{money(t.amount, @locale, c.currency)}</span>
                        <span class="muted">({dgettext("sales", "%{count} lines", count: t.lines)})</span>
                      </li>
                    </ul>
                  </td>
                </tr>
              <% end %>
            </tbody>
          </table>
        </div>
      </div>
      <p class="muted">
        {dgettext(
          "sales",
          "No net amount is calculated: the sign of fee and tax lines in the Google report is not verified. Months are calendar months (UTC), not Apple fiscal months, and the two sections are never added up."
        )}
      </p>
    </section>
    """
  end
end
