defmodule MetriOwlWeb.SalesComponents do
  @moduledoc """
  Building blocks of the sales pages (owner: ui agent, styles in `assets/css/areas/sales.css`, prefix `sx`).

    * formatting: counts, ratios, **money per currency** (never converted, `—` for `nil`), dates (Apple report days, PT)
    * `filter_bar/1` – period presets, range, granularity, comparison, apps, store (App Store / Google Play), country,
      platform, currency (URL state)
    * `store_badge/1`, `store_name/1`, `store_color/1` – the two stores with a stable chart colour each (App Store
      `--chart-1`, Google Play `--chart-3`); a store is always named in text, never marked by colour alone
    * `count_tile/1`, `money_tile/1` – KPI tiles with delta, definition tooltip and footnote
    * `chart/1` – server-rendered line/bar chart with legend, hover tooltip (hook `SalesChart`), release markers and a
      screen-reader table
    * `availability_banner/1`, `data_footnote/1`, `no_source_state/1`, `loading_state/1`, `error_state/1`,
      `async_boundary/1` – states
    * pills for severity, confidence and state, caveat lists, definitions

  Hard rules: money is shown per currency chip and only where the caller passes it (non-financial actors never get
  money keys); missing data is `—`, never `0`; correlations are worded as such.
  """
  use MetriOwlWeb, :html

  import MetriOwlWeb.InsightsComponents, only: [delta: 1, meter: 1]

  alias MetriOwl.Sales.{Filters, Money}
  alias MetriOwlWeb.{Format, I18n}
  alias MetriOwlWeb.SalesLive.State
  alias Phoenix.LiveView.AsyncResult

  @dash "—"

  # ------------------------------------------------------------------------------------------------ formatting

  @symbols %{
    "EUR" => "€",
    "USD" => "$",
    "GBP" => "£",
    "JPY" => "¥",
    "CNY" => "CN¥",
    "CAD" => "CA$",
    "AUD" => "A$",
    "NZD" => "NZ$",
    "MXN" => "MX$",
    "HKD" => "HK$",
    "SGD" => "S$",
    "TWD" => "NT$",
    "INR" => "₹",
    "KRW" => "₩",
    "BRL" => "R$",
    "ILS" => "₪",
    "PHP" => "₱",
    "VND" => "₫"
  }
  @zero_decimals ~w(JPY KRW VND CLP ISK PYG UGX XAF XOF)
  @months_de ~w(Jan Feb Mär Apr Mai Jun Jul Aug Sep Okt Nov Dez)
  @months_en ~w(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec)

  @doc "Text of a `%{de:, en:}` pair (or a plain string) in the locale; `—` for `nil`."
  def text(nil, _locale), do: @dash
  def text(%{de: de, en: en}, locale), do: I18n.tr(locale, de, en)
  def text(value, _locale) when is_binary(value), do: value
  def text(_value, _locale), do: @dash

  @doc "Count with grouping, `—` for `nil`."
  def count(value, locale), do: Format.int(value, locale)

  @doc "Ratio (0.034) as percent."
  def ratio(value, locale), do: Format.pct(value, locale, 1)

  @doc "Signed relative change (ratio) as `+12 %`, `—` when not computable."
  def signed_pct(value, locale), do: if(is_number(value), do: Format.signed_pct(value, locale), else: @dash)

  @doc "Numbers (floats, ints, Decimals, nil) for plotting and display."
  def to_number(nil), do: nil
  def to_number(%Decimal{} = d), do: Decimal.to_float(d)
  def to_number(n) when is_integer(n), do: n * 1.0
  def to_number(n) when is_float(n), do: n
  def to_number(_), do: nil

  @doc "Amount in a currency: `1.234,50 €` (de) / `€1,234.50` (en); never converts, `—` for `nil`."
  def money(value, locale, currency) do
    case to_number(value) do
      nil ->
        @dash

      number ->
        digits = if currency in @zero_decimals, do: 0, else: 2
        amount = Format.number(abs(number), locale, digits, digits)
        sign = if number < 0, do: "−", else: ""
        symbol = Map.get(@symbols, currency, currency)
        glue = if String.length(symbol) > 1 and not String.ends_with?(symbol, "$"), do: " ", else: ""

        if locale == "en", do: "#{sign}#{symbol}#{glue}#{amount}", else: "#{sign}#{amount} #{symbol}"
    end
  end

  @doc "Signed amount change (`+1,20 €`)."
  def signed_money(value, locale, currency) do
    case to_number(value) do
      nil -> @dash
      n when n > 0 -> "+" <> money(n, locale, currency)
      n -> money(n, locale, currency)
    end
  end

  @doc "Value by format: `:int`, `:rate`, `:rating`, `{:money, currency}`."
  def fmt(nil, _format, _locale), do: @dash
  def fmt(value, :int, locale), do: Format.int(to_number(value), locale)
  def fmt(value, :rate, locale), do: Format.pct(to_number(value), locale, 1)
  def fmt(value, :rating, locale), do: Format.num(to_number(value), locale, 2)
  def fmt(value, {:money, currency}, locale), do: money(value, locale, currency)

  @doc "`05.10.2026 – 03.11.2026`."
  def range_label({from, to}, locale), do: range_label(from, to, locale)
  def range_label(from, to, locale), do: "#{Format.date(from, locale)} – #{Format.date(to, locale)}"

  @doc "Label of a time bucket for the granularity (full form for tooltips and tables)."
  def bucket_label(bucket, granularity, locale)

  def bucket_label(%{date: %NaiveDateTime{} = at}, :minute, _locale), do: Calendar.strftime(at, "%H:%M")

  def bucket_label(%{date: %NaiveDateTime{} = at}, :hour, locale),
    do: "#{Format.short_date(NaiveDateTime.to_date(at), locale)} #{Calendar.strftime(at, "%H:00")}"

  def bucket_label(%{date: date}, :day, locale), do: Format.date(date, locale)

  def bucket_label(%{date: date, period_end: stop}, :week, locale),
    do: "#{Format.short_date(date, locale)} – #{Format.date(stop, locale)}"

  def bucket_label(%{date: date}, :month, locale), do: month_label(date, locale)
  def bucket_label(%{date: date}, :year, _locale), do: Integer.to_string(date.year)
  def bucket_label(%{date: date}, _other, locale), do: Format.date(date, locale)

  defp tick_label(%{date: %NaiveDateTime{} = at}, :minute, _locale), do: Calendar.strftime(at, "%H:%M")
  defp tick_label(%{date: %NaiveDateTime{} = at}, :hour, _locale), do: Calendar.strftime(at, "%H:00")
  defp tick_label(%{date: date}, :day, locale), do: Format.short_date(date, locale)
  defp tick_label(%{date: date}, :week, locale), do: Format.short_date(date, locale)
  defp tick_label(%{date: date}, :month, locale), do: month_label(date, locale)
  defp tick_label(%{date: date}, :year, _locale), do: Integer.to_string(date.year)
  defp tick_label(%{date: date}, _other, locale), do: Format.short_date(date, locale)

  @doc "Month and year (`Nov 2026`)."
  def month_label(date, locale) do
    names = if locale == "en", do: @months_en, else: @months_de
    "#{Enum.at(names, date.month - 1)} #{date.year}"
  end

  # ------------------------------------------------------------------------------------------------ labels

  @doc "Display name of a platform code."
  def platform_name("other"), do: dgettext("sales", "Other")
  def platform_name(code), do: Format.platform_label(code)

  @doc "Product kind label."
  def kind_name("app"), do: dgettext("sales", "App")
  def kind_name("iap"), do: dgettext("sales", "In-app purchase")
  def kind_name("subscription"), do: dgettext("sales", "Subscription")
  def kind_name("bundle"), do: dgettext("sales", "Bundle")
  def kind_name(_), do: dgettext("sales", "Other")

  @doc "Insight kind label."
  def insight_kind("sales_drop"), do: dgettext("sales", "Sales dropped")
  def insight_kind("sales_surge"), do: dgettext("sales", "Sales rose")
  def insight_kind("downloads_drop"), do: dgettext("sales", "Downloads dropped")
  def insight_kind("downloads_surge"), do: dgettext("sales", "Downloads rose")
  def insight_kind("conversion_decline"), do: dgettext("sales", "Conversion declined")
  def insight_kind("rating_drop_after_release"), do: dgettext("sales", "Rating dropped after a release")
  def insight_kind("revenue_up_negative_reviews_up"), do: dgettext("sales", "Revenue up, negative reviews up")
  def insight_kind("negative_reviews_sales_down"), do: dgettext("sales", "Negative reviews up, sales down")
  def insight_kind("release_effect"), do: dgettext("sales", "Figures differ around a release")
  def insight_kind("sync_failure"), do: dgettext("sales", "Data import problem")
  def insight_kind(other), do: MetriOwlWeb.UILabels.humanize(other)

  @doc "Subscription event name label (Apple event names)."
  def event_name("Subscribe"), do: dgettext("sales", "New subscriptions")
  def event_name("Renew"), do: dgettext("sales", "Renewals")
  def event_name("Cancel"), do: dgettext("sales", "Cancellations")
  def event_name("Reactivate"), do: dgettext("sales", "Reactivations")
  def event_name("Paid Subscription from Free Trial"), do: dgettext("sales", "Paid after free trial")
  def event_name("Refund"), do: dgettext("sales", "Refunds")
  def event_name(other), do: other

  # ------------------------------------------------------------------------------------------------ stores

  @store_colors %{"apple" => 1, "google_play" => 3}

  @doc "Display name of a store (translated)."
  def store_name("apple"), do: dgettext("sales", "App Store")
  def store_name("google_play"), do: dgettext("sales", "Google Play")
  def store_name("all"), do: dgettext("sales", "App Store + Google Play")
  def store_name(_), do: @dash

  @doc "Stable categorical chart colour (`--chart-N`) of a store; neutral series use other numbers."
  def store_color(store), do: Map.get(@store_colors, store, 7)

  @doc "Colour of the combined (both stores) series: units sold."
  def combined_color, do: 2

  @doc "True when a list of stores contains Google Play."
  def google?(stores), do: "google_play" in List.wrap(stores)

  attr :store, :string, required: true

  @doc "Small badge naming a store, with its chart colour as a dot (the name carries the meaning)."
  def store_badge(assigns) do
    ~H"""
    <span class="sxStoreBadge" data-store={@store} style={"--sx-c: var(--chart-#{store_color(@store)})"}>
      <i aria-hidden="true"></i>{store_name(@store)}
    </span>
    """
  end

  # ------------------------------------------------------------------------------------------------ definitions

  @doc "Official definition text of a measure (shown as tooltip and in the definitions list)."
  def definition_text(:downloads),
    do:
      dgettext(
        "sales",
        "Downloads = first-time downloads + re-downloads (units of app rows in the Sales reports). Updates are not counted."
      )

  def definition_text(:first_downloads),
    do: dgettext("sales", "First-time downloads: a person downloads the app for the first time.")

  def definition_text(:redownloads),
    do: dgettext("sales", "Re-downloads: the app is downloaded again (without automatic updates and restores).")

  def definition_text(:units_sold),
    do:
      dgettext(
        "sales",
        "Units sold: paid app downloads, in-app purchases and subscriptions (net of refunds). A count, not an amount."
      )

  def definition_text(:transactions),
    do: dgettext("sales", "Transactions: number of report rows (purchases), not units.")

  def definition_text(:refunds), do: dgettext("sales", "Refunds: absolute number of returned units.")

  def definition_text(:proceeds),
    do:
      dgettext(
        "sales",
        "Proceeds: developer proceeds × units, after Apple's commission and taxes. Shown per currency, never converted."
      )

  def definition_text(:revenue),
    do:
      dgettext(
        "sales",
        "Customer billing: customer price × units. Includes taxes and is not your earnings. Shown per currency."
      )

  def definition_text(:impressions),
    do:
      dgettext(
        "sales",
        "Impressions: the app was shown for more than one second on the Today, Games, Apps or Search tabs (includes product page views)."
      )

  def definition_text(:page_views),
    do: dgettext("sales", "Product page views: how often the product page was opened.")

  def definition_text(:conversion),
    do:
      dgettext(
        "sales",
        "Apple's conversion rate = downloads and pre-orders ÷ unique device impressions. Our ratios use counts from the Analytics reports and are not the same as Apple's dashboard."
      )

  def definition_text(:installs),
    do:
      dgettext(
        "sales",
        "Installs (Google Play): daily user installs, i.e. users who installed the app on at least one device that day, according to the Google install statistics. Not the same as App Store downloads and never added to them."
      )

  def definition_text(:uninstalls),
    do: dgettext("sales", "Uninstalls (Google Play): daily user uninstalls according to the Google install statistics.")

  def definition_text(:device_installs),
    do:
      dgettext(
        "sales",
        "Device installs (Google Play): installs counted per device; a user with two devices counts twice."
      )

  def definition_text(:active_devices),
    do:
      dgettext(
        "sales",
        "Active devices (Google Play): a snapshot of one day (devices on which the app is installed and active). It is not added up over days."
      )

  def definition_text(:google_billing),
    do:
      dgettext(
        "sales",
        "Google Play reports what the buyer paid (incl. taxes, in the buyer's currency) but no developer proceeds per sale. Earnings after Google's fee and taxes appear monthly in the payouts."
      )

  def definition_text(:stores),
    do:
      dgettext(
        "sales",
        "Units sold, transactions and customer billing mean the same in both stores and are shown combined (money per currency, never converted). Downloads (App Store) and installs (Google Play) are different measures and are shown side by side."
      )

  def definition_text(:withheld),
    do:
      dgettext(
        "sales",
        "Apple leaves out Analytics rows with fewer than 5 users. A missing row means withheld data, not zero."
      )

  attr :term, :atom, required: true
  attr :id, :string, required: true
  attr :label, :string, default: nil

  @doc "Small `?` button with a tooltip that is also reachable by keyboard and screen reader."
  def definition(assigns) do
    assigns = assign(assigns, text: definition_text(assigns.term))

    ~H"""
    <span class="sxDef">
      <button
        type="button"
        class="sxDefBtn"
        aria-describedby={"#{@id}-def"}
        aria-label={dgettext("sales", "Definition") <> if(@label, do: ": #{@label}", else: "")}
      >?</button>
      <span role="tooltip" id={"#{@id}-def"} class="sxDefTip">{@text}</span>
    </span>
    """
  end

  # ------------------------------------------------------------------------------------------------ states

  attr :locale, :string, default: "de"
  attr :can_admin, :boolean, default: false

  @doc "Nothing is connected yet: what to do next."
  def no_source_state(assigns) do
    ~H"""
    <.empty_state
      icon="revenue"
      title={dgettext("sales", "No sales data yet")}
      text={
        dgettext(
          "sales",
          "Connect an App Store Connect account and enter the vendor number. Downloads and units come from the Sales reports of Apple; the API key needs the Sales, Finance or Admin role."
        )
      }
    >
      <:action>
        <.link :if={@can_admin} navigate="/stores" class="button">
          {dgettext("sales", "Connect sales data")}
        </.link>
        <span :if={!@can_admin} class="muted">
          {dgettext("sales", "Ask a workspace administrator to connect the sales data source.")}
        </span>
      </:action>
    </.empty_state>
    """
  end

  @doc "Skeleton while data loads."
  def loading_state(assigns) do
    ~H"""
    <div class="sxLoading" role="status" aria-live="polite">
      <span class="srOnly">{dgettext("sales", "Loading data …")}</span>
      <div class="skeleton block"></div>
      <div class="skeleton block"></div>
      <div class="skeleton text"></div>
    </div>
    """
  end

  attr :detail, :string, default: nil

  @doc "Friendly error (no exception text)."
  def error_state(assigns) do
    ~H"""
    <div class="notice bad sxError" role="alert">
      <strong>{dgettext("sales", "The data could not be loaded.")}</strong>
      <p>
        {@detail ||
          dgettext("sales", "Please reload the page. If the problem stays, check the sync status in the settings.")}
      </p>
    </div>
    """
  end

  attr :result, :any, required: true, doc: "Phoenix.LiveView.AsyncResult"
  slot :inner_block, required: true

  @doc "Renders loading / error / content of an `assign_async` result; keeps old content (dimmed) while it reloads."
  def async_boundary(assigns) do
    loading? = match?(%AsyncResult{loading: l} when l not in [nil, false], assigns.result)
    assigns = assign(assigns, :busy, loading?)

    ~H"""
    <div class={["sxAsync", @busy && "sxBusy"]} aria-busy={to_string(@busy)}>
      <.async_result :let={data} assign={@result}>
        <:loading><.loading_state /></:loading>
        <:failed :let={_failure}><.error_state /></:failed>
        {render_slot(@inner_block, data)}
      </.async_result>
    </div>
    """
  end

  attr :availability, :map, required: true
  attr :locale, :string, default: "de"
  attr :can_admin, :boolean, default: false

  @doc "Stale / partial / empty banner; nothing for complete data."
  def availability_banner(assigns) do
    status = assigns.availability[:status]
    stores = assigns.availability |> Map.get(:stores, %{}) |> Enum.sort_by(&elem(&1, 0))
    only_google? = match?([{"google_play", _}], stores)

    assigns =
      assign(assigns,
        status: status,
        note: text(assigns.availability[:note], assigns.locale),
        stores: if(length(stores) > 1, do: stores, else: []),
        only_google?: only_google?
      )

    ~H"""
    <div :if={@status == :stale and !@only_google?} class="notice warn sxBanner" role="status">
      <strong>{dgettext("sales", "The data is not up to date")}</strong>
      <p>
        {dgettext(
          "sales",
          "The newest imported Apple report day is %{date} (PT). Newer reports have not been imported yet.",
          date: Format.date(@availability[:data_through], @locale)
        )}
        <.link :if={@can_admin} navigate="/stores">{dgettext("sales", "Check sync status")}</.link>
      </p>
    </div>
    <div :if={@status == :stale and @only_google?} class="notice warn sxBanner" role="status">
      <strong>{dgettext("sales", "The data is not up to date")}</strong>
      <p>
        {dgettext(
          "sales",
          "The newest imported Google Play day is %{date}. Google updates its monthly report files once a day.",
          date: Format.date(@availability[:data_through], @locale)
        )}
        <.link :if={@can_admin} navigate="/stores">{dgettext("sales", "Check sync status")}</.link>
      </p>
    </div>
    <div
      :for={{store, a} <- @stores}
      :if={a.status in [:stale, :partial]}
      class="notice info sxBanner"
      role="status"
      data-store-banner={store}
    >
      <strong><.store_badge store={store} /></strong>
      <p>
        <%= if a.status == :stale do %>
          {dgettext("sales", "Data only through %{date}; newer reports have not been imported yet.",
            date: Format.date(a.data_through, @locale)
          )}
        <% else %>
          {dgettext("sales", "%{count} days in this period have no data yet; figures may be incomplete.",
            count: length(a.missing_days || [])
          )}
        <% end %>
      </p>
    </div>
    <p :if={@stores != [] and @status in [:partial, :stale]} class="muted sxBannerNote">
      {dgettext(
        "sales",
        "Combined figures are only complete for days that every store has imported; the change against the comparison period uses those days."
      )}
    </p>
    <div :if={@status == :partial and @stores == []} class="notice info sxBanner" role="status">
      <strong>{dgettext("sales", "Some data is missing")}</strong>
      <p>
        {dgettext("sales", "%{count} report days in this period have no data yet; figures may be incomplete.",
          count: length(@availability[:missing_days] || [])
        )}
      </p>
    </div>
    <div :if={@status == :empty} class="notice info sxBanner" role="status">
      <strong>{dgettext("sales", "No rows in this period")}</strong>
      <p>
        {dgettext(
          "sales",
          "The source is current, but Apple reported nothing for these filters. Missing data is shown as —, not as 0."
        )}
      </p>
    </div>
    <p :if={@status in [:stale, :partial, :empty] and @note != "—"} class="muted sxBannerNote">{@note}</p>
    """
  end

  attr :availability, :map, required: true
  attr :locale, :string, default: "de"

  @doc "Footnote: data through <date> (Apple report day, PT) and last import."
  def data_footnote(assigns) do
    stores = assigns.availability |> Map.get(:stores, %{}) |> Enum.sort_by(&elem(&1, 0))
    assigns = assign(assigns, stores: stores, google?: google?(Enum.map(stores, &elem(&1, 0))))

    ~H"""
    <p :if={@stores != [] and @google?} class="sxFootnote" data-footnote="stores">
      <%= for {{store, a}, i} <- Enum.with_index(@stores) do %>
        <span :if={i > 0}> · </span>
        <span>
          {store_name(store)}:
          <%= if a.data_through do %>
            {dgettext("sales", "data through %{date}", date: Format.date(a.data_through, @locale))}
          <% else %>
            {dgettext("sales", "no days imported yet")}
          <% end %>
          ({if store == "apple",
            do: dgettext("sales", "Pacific report days"),
            else: dgettext("sales", "UTC order days of the monthly file")})
        </span>
      <% end %>
      <span :if={@availability[:last_success_at]}>
        · {dgettext("sales", "last import %{when}", when: Format.relative(@availability[:last_success_at], @locale))}
      </span>
    </p>
    <p :if={!(@stores != [] and @google?)} class="sxFootnote">
      <%= if @availability[:data_through] do %>
        {dgettext("sales", "Data through %{date} (Apple report day, PT)",
          date: Format.date(@availability[:data_through], @locale)
        )}
      <% else %>
        {dgettext("sales", "No report days imported yet (Apple report days, PT)")}
      <% end %>
      <span :if={@availability[:last_success_at]}>
        · {dgettext("sales", "last import %{when}", when: Format.relative(@availability[:last_success_at], @locale))}
      </span>
    </p>
    """
  end

  attr :text, :string, required: true

  @doc "Small note for actors without financial access (no amounts, no placeholders)."
  def finance_note(assigns) do
    ~H"""
    <p class="sxFinanceNote muted">
      <.icon name="security" size={14} /> {@text}
    </p>
    """
  end

  def finance_note_text, do: dgettext("sales", "Financial data is only visible to authorised people.")

  # ------------------------------------------------------------------------------------------------ pills

  attr :severity, :string, required: true

  def severity_pill(assigns) do
    {tone, icon, label} =
      case to_string(assigns.severity) do
        "critical" -> {"bad", "alert", dgettext("sales", "Critical")}
        "warning" -> {"warn", "alert", dgettext("sales", "Warning")}
        _ -> {"info", "activity", dgettext("sales", "Notice")}
      end

    assigns = assign(assigns, tone: tone, icon: icon, label: label)

    ~H"""
    <span class={["badge", @tone, "sxPill"]}><.icon name={@icon} size={12} />{@label}</span>
    """
  end

  attr :confidence, :any, required: true

  def confidence_pill(assigns) do
    {tone, label, level} =
      case to_string(assigns.confidence) do
        "high" -> {"good", dgettext("sales", "High confidence"), 3}
        "medium" -> {"info", dgettext("sales", "Medium confidence"), 2}
        _ -> {"warn", dgettext("sales", "Low confidence"), 1}
      end

    assigns = assign(assigns, tone: tone, label: label, level: level)

    ~H"""
    <span
      class={["badge", @tone, "sxPill"]}
      title={dgettext("sales", "How reliable the comparison is (sample size, complete days, overlapping releases)")}
    >
      <span class="sxLevel" aria-hidden="true">
        <i class={@level >= 1 && "on"}></i><i class={@level >= 2 && "on"}></i><i class={@level >= 3 && "on"}></i>
      </span>
      {@label}
    </span>
    """
  end

  attr :state, :string, required: true

  def state_pill(assigns) do
    {tone, label} =
      case to_string(assigns.state) do
        "open" -> {"warn", dgettext("sales", "Open")}
        "acknowledged" -> {"info", dgettext("sales", "Acknowledged")}
        _ -> {"good", dgettext("sales", "Resolved")}
      end

    assigns = assign(assigns, tone: tone, label: label)

    ~H"""
    <span class={["badge dot", @tone, "sxPill"]}>{@label}</span>
    """
  end

  attr :caveats, :list, default: []
  attr :locale, :string, default: "de"

  @doc "Reasons to treat a figure with care."
  def caveat_list(assigns) do
    ~H"""
    <ul :if={@caveats != []} class="sxCaveats" aria-label={dgettext("sales", "Caveats")}>
      <li :for={caveat <- @caveats}>
        <.icon name="alert" size={13} />
        <span>{I18n.tr(
          @locale,
          Map.get(caveat, :de) || Map.get(caveat, "de"),
          Map.get(caveat, :en) || Map.get(caveat, "en")
        )}</span>
      </li>
    </ul>
    """
  end

  # ------------------------------------------------------------------------------------------------ money

  attr :money, :any, default: nil, doc: "Money.t() | nil"
  attr :locale, :string, default: "de"

  @doc "One chip per currency (never summed across currencies); `—` without data."
  def money_chips(assigns) do
    ~H"""
    <span :if={Money.empty?(@money)} class="muted">{dash()}</span>
    <ul :if={!Money.empty?(@money)} class="sxChips">
      <li :for={{currency, amount} <- Money.entries(@money)}>
        <span class="sxChipCur">{currency}</span>
        <span class="sxChipVal">{money(amount, @locale, currency)}</span>
      </li>
    </ul>
    """
  end

  def dash, do: @dash

  # ------------------------------------------------------------------------------------------------ tiles

  attr :change, :any, default: nil, doc: "%{abs, pct} or nil"
  attr :locale, :string, default: "de"
  attr :positive_is_good, :boolean, default: true
  attr :label, :string, default: nil

  @doc "Delta chip from a `Kpis.change`."
  def change_delta(assigns) do
    pct = assigns.change && assigns.change[:pct]
    assigns = assign(assigns, pct: pct, shown: signed_pct(pct, assigns.locale))

    ~H"""
    <.delta value={@pct} text={@shown} positive_is_good={@positive_is_good} label={@label} />
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :value, :any, required: true, doc: "number or nil"
  attr :change, :any, default: nil
  attr :compare_label, :string, default: nil
  attr :term, :atom, default: nil
  attr :positive_is_good, :boolean, default: true
  attr :locale, :string, default: "de"
  attr :href, :string, default: nil
  slot :foot

  @doc "Count tile: `—` for `nil`, delta only when a comparison exists."
  def count_tile(assigns) do
    ~H"""
    <div class="ixKpi sxTile" id={@id}>
      <span class="ixKpiLabel">{@label}<.definition :if={@term} term={@term} id={@id} label={@label} /></span>
      <div class="ixKpiValueRow">
        <span class="ixKpiValue">{count(@value, @locale)}</span>
      </div>
      <div :if={@change || @compare_label} class="ixKpiDelta">
        <.change_delta :if={@change} change={@change} locale={@locale} positive_is_good={@positive_is_good} label={@label} />
        <span :if={@compare_label} class="ixKpiCompare">{@compare_label}</span>
      </div>
      <div :if={@foot != []} class="ixKpiFoot">{render_slot(@foot)}</div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :money, :any, default: nil
  attr :change, :any, default: nil, doc: "%{currency => %{abs, pct}} or nil"
  attr :compare_label, :string, default: nil
  attr :term, :atom, default: nil
  attr :positive_is_good, :boolean, default: true
  attr :locale, :string, default: "de"
  slot :foot

  @doc "Money tile: one row per currency with its own delta; only rendered for financial actors."
  def money_tile(assigns) do
    ~H"""
    <div class="ixKpi sxTile sxMoneyTile" id={@id}>
      <span class="ixKpiLabel">{@label}<.definition :if={@term} term={@term} id={@id} label={@label} /></span>
      <span :if={Money.empty?(@money)} class="ixKpiValue">{dash()}</span>
      <ul :if={!Money.empty?(@money)} class="sxMoneyRows" aria-label={@label}>
        <li :for={{currency, amount} <- Money.entries(@money)}>
          <span class="sxChipCur">{currency}</span>
          <span class="sxMoneyVal">{money(amount, @locale, currency)}</span>
          <.change_delta
            :if={@change}
            change={@change[currency]}
            locale={@locale}
            positive_is_good={@positive_is_good}
            label={"#{@label} #{currency}"}
          />
        </li>
      </ul>
      <div :if={@compare_label} class="ixKpiDelta"><span class="ixKpiCompare">{@compare_label}</span></div>
      <div :if={@foot != []} class="ixKpiFoot">{render_slot(@foot)}</div>
    </div>
    """
  end

  # ------------------------------------------------------------------------------------------------ filter bar

  attr :id, :string, default: "sales-filters"
  attr :filters, :map, required: true
  attr :path, :string, required: true
  attr :apps, :list, default: []
  attr :locale, :string, default: "de"
  attr :financial, :boolean, default: false
  attr :currencies, :list, default: []
  attr :drop, :list, default: [], doc: "query keys kept out of the URL (e.g. [\"apps\"] on app pages)"
  attr :query_extra, :map, default: %{}, doc: "extra params kept on every link (e.g. tab)"
  attr :reset_query, :map, default: %{}, doc: "params of the reset link besides `query_extra`"

  attr :fields, :list,
    default: [:range, :granularity, :compare, :apps, :store, :country, :platform, :currency],
    doc:
      "also `:kind` (product kind), `:activity` (hide apps without activity) and `:amounts` (money per currency, converted or payouts), opt-in"

  attr :target_currency, :string, default: "EUR", doc: "currency of converted amounts (field `:amounts`)"
  attr :target_currencies, :list, default: [], doc: "currencies the target can be switched to (field `:amounts`)"

  attr :stores, :list,
    default: [],
    doc: "stores that have a source; the store chips show when there are two (or a store filter is active)"

  @doc "Filter form: presets are links, everything else is a `phx-change` form (event `filter`)."
  def filter_bar(assigns) do
    f = assigns.filters

    assigns =
      assign(assigns,
        presets:
          for days <- State.presets() do
            query = State.preset_query(f, days, drop: assigns.drop) |> Map.merge(assigns.query_extra)
            %{days: days, href: State.href(assigns.path, query), active: State.preset_active?(f, days)}
          end,
        selected_apps: f.app_ids || [],
        reset_href: State.href(assigns.path, Map.merge(assigns.query_extra, assigns.reset_query)),
        currency_options: Enum.uniq(assigns.currencies ++ List.wrap(f.currency)),
        show_stores: :store in assigns.fields and (length(assigns.stores) > 1 or not is_nil(Map.get(f, :store))),
        store_options: [
          {"", dgettext("sales", "All stores")},
          {"apple", dgettext("sales", "App Store")},
          {"google_play", dgettext("sales", "Google Play")}
        ]
      )

    ~H"""
    <form id={@id} class="sxFilters" phx-change="filter" phx-submit="filter" aria-label={dgettext("sales", "Filters")}>
      <div :if={:range in @fields} class="sxPresets" role="group" aria-label={dgettext("sales", "Period")}>
        <.link
          :for={p <- @presets}
          patch={p.href}
          class={["sxPreset", p.active && "active"]}
          aria-current={if p.active, do: "true"}
        >
          {if p.days == 1, do: dgettext("sales", "Last day"), else: dgettext("sales", "%{days} days", days: p.days)}
        </.link>
      </div>
      <fieldset :if={@show_stores} class="sxStoreChips" id={"#{@id}-store"}>
        <legend>{dgettext("sales", "Store")}</legend>
        <label
          :for={{value, label} <- @store_options}
          class={["sxStoreChip", (Map.get(@filters, :store) || "") == value && "active"]}
        >
          <input type="radio" name="store" value={value} checked={(Map.get(@filters, :store) || "") == value} />
          <span>{label}</span>
        </label>
      </fieldset>
      <div class="sxFilterGrid">
        <label :if={:range in @fields} class="sxField">
          <span>{dgettext("sales", "From")}</span>
          <input type="date" name="from" value={Date.to_iso8601(@filters.from)} min="2008-07-10" phx-debounce="400" />
        </label>
        <label :if={:range in @fields} class="sxField">
          <span>{dgettext("sales", "To")}</span>
          <input type="date" name="to" value={Date.to_iso8601(@filters.to)} min="2008-07-10" phx-debounce="400" />
        </label>
        <label :if={:granularity in @fields} class="sxField">
          <span>{dgettext("sales", "Granularity")}</span>
          <select name="granularity">
            <option :for={g <- ~w(day week month year)a} value={g} selected={@filters.granularity == g}>
              {granularity_name(g)}
            </option>
          </select>
        </label>
        <label :if={:compare in @fields} class="sxField">
          <span>{dgettext("sales", "Compare with")}</span>
          <select name="compare">
            <option :for={c <- ~w(previous_period previous_year none)a} value={c} selected={@filters.compare == c}>
              {compare_name(c)}
            </option>
          </select>
        </label>
        <details :if={:apps in @fields and length(@apps) > 1} class="sxApps" phx-mounted={JS.ignore_attributes(["open"])}>
          <summary>
            <span class="sxFieldLabel">{dgettext("sales", "Apps")}</span>
            <span class="sxAppsValue">{apps_summary(@selected_apps, @apps)}</span>
          </summary>
          <div class="sxAppsList">
            <label :for={app <- @apps} class="sxCheck">
              <input type="checkbox" name="apps[]" value={app.id} checked={app.id in @selected_apps} />
              <span>{app.name}</span>
            </label>
          </div>
        </details>
        <label :if={:country in @fields} class="sxField">
          <span>{dgettext("sales", "Country")}</span>
          <input
            type="text"
            name="country"
            value={@filters.country}
            maxlength="2"
            pattern="[A-Za-z]{2}"
            placeholder="DE"
            autocomplete="off"
            phx-debounce="500"
          />
        </label>
        <label :if={:platform in @fields} class="sxField">
          <span>{dgettext("sales", "Platform")}</span>
          <select name="platform">
            <option value="">{dgettext("sales", "All")}</option>
            <option :for={p <- ~w(ios macos tvos visionos android other)} value={p} selected={@filters.platform == p}>
              {platform_name(p)}
            </option>
          </select>
        </label>
        <label :if={:kind in @fields} class="sxField">
          <span>{dgettext("sales", "Product type")}</span>
          <select name="kind">
            <option value="">{dgettext("sales", "All products")}</option>
            <option :for={k <- Filters.kinds()} value={k} selected={Map.get(@filters, :kind) == k}>
              {kind_filter_name(k)}
            </option>
          </select>
        </label>
        <label :if={:activity in @fields} class="sxField">
          <span>{dgettext("sales", "Activity")}</span>
          <select name="activity">
            <option value="">{dgettext("sales", "All apps")}</option>
            <option value="active" selected={Map.get(@filters, :activity) == "active"}>
              {dgettext("sales", "Only apps with activity")}
            </option>
            <option :if={@financial} value="revenue" selected={Map.get(@filters, :activity) == "revenue"}>
              {dgettext("sales", "Only apps with revenue")}
            </option>
          </select>
        </label>
        <label :if={:amounts in @fields and @financial} class="sxField">
          <span>{dgettext("sales", "Amounts")}</span>
          <select name="amounts">
            <option value="">{dgettext("sales", "Per currency")}</option>
            <option value="converted" selected={Map.get(@filters, :amounts) == "converted"}>
              {dgettext("sales", "Converted into %{currency}", currency: @target_currency)}
            </option>
            <option value="payouts" selected={Map.get(@filters, :amounts) == "payouts"}>
              {dgettext("sales", "Actual payouts (monthly)")}
            </option>
          </select>
        </label>
        <label
          :if={
            :amounts in @fields and @financial and Map.get(@filters, :amounts) == "converted" and @target_currencies != []
          }
          class="sxField"
        >
          <span>{dgettext("sales", "Target currency")}</span>
          <select name="target">
            <option :for={c <- @target_currencies} value={c} selected={c == @target_currency}>{c}</option>
          </select>
        </label>
        <label :if={:currency in @fields and @financial} class="sxField">
          <span>{dgettext("sales", "Currency")}</span>
          <input
            type="text"
            name="currency"
            value={@filters.currency}
            maxlength="3"
            pattern="[A-Za-z]{3}"
            placeholder="EUR"
            list={"#{@id}-currencies"}
            autocomplete="off"
            phx-debounce="500"
          />
          <datalist id={"#{@id}-currencies"}><option :for={c <- @currency_options} value={c}></option></datalist>
        </label>
      </div>
      <div class="sxFilterActions">
        <button type="submit" class="button secondary sm">{dgettext("sales", "Apply")}</button>
        <.link patch={@reset_href} class="button ghost sm">{dgettext("sales", "Reset")}</.link>
      </div>
    </form>
    """
  end

  @doc "Label of a product kind filter value."
  def kind_filter_name("app"), do: dgettext("sales", "App downloads")
  def kind_filter_name("iap"), do: dgettext("sales", "In-app purchases")
  def kind_filter_name("subscription"), do: dgettext("sales", "Subscriptions")
  def kind_filter_name(other), do: to_string(other)

  def granularity_name(:day), do: dgettext("sales", "Day")
  def granularity_name(:week), do: dgettext("sales", "Week")
  def granularity_name(:month), do: dgettext("sales", "Month")
  def granularity_name(:year), do: dgettext("sales", "Year")

  def compare_name(:previous_period), do: dgettext("sales", "Previous period")
  def compare_name(:previous_year), do: dgettext("sales", "Previous year")
  def compare_name(:none), do: dgettext("sales", "No comparison")

  defp apps_summary([], _apps), do: dgettext("sales", "All apps")

  defp apps_summary([id], apps) do
    case Enum.find(apps, &(&1.id == id)) do
      nil -> dgettext("sales", "1 app")
      app -> app.name
    end
  end

  defp apps_summary(ids, _apps), do: dgettext("sales", "%{count} apps", count: length(ids))

  @doc "Label for the comparison period under a tile."
  def compare_label(nil, _locale), do: nil

  def compare_label({from, to}, locale),
    do: dgettext("sales", "vs. %{range}", range: range_label(from, to, locale))

  # ------------------------------------------------------------------------------------------------ chart

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :subtitle, :string, default: nil
  attr :buckets, :list, required: true, doc: "[%{date, period_end, complete, partial}]"

  attr :series, :list,
    required: true,
    doc: "[%{key, label, color (1..8), format, values: [number|Decimal|nil], previous: list | nil}]"

  attr :granularity, :atom,
    default: :day,
    doc: ":day | :week | :month | :year, or :minute / :hour for NaiveDateTime buckets"

  attr :kind, :atom, default: :line, values: [:line, :bars]
  attr :markers, :list, default: [], doc: "[%{index, label}] (release markers)"
  attr :locale, :string, default: "de"
  attr :height, :integer, default: 180
  attr :y_min, :any, default: nil
  attr :y_max, :any, default: nil
  attr :previous_label, :string, default: nil
  attr :incomplete_label, :string, default: nil, doc: "legend text of dashed (incomplete) periods"

  @doc """
  Line or column chart: one y axis, thin marks (2 px lines, columns up to 24 px), selective axis labels, a legend for
  two or more series (or a comparison), dashed segments for incomplete periods, hover/focus tooltip through the
  `SalesChart` hook and a screen-reader table with every value.
  """
  def chart(assigns) do
    assigns = prepare_chart(assigns)

    ~H"""
    <figure
      class="sxChart"
      id={@id}
      phx-hook="SalesChart"
      data-chart={@json}
      aria-labelledby={"#{@id}-title"}
    >
      <figcaption class="sxChartHead">
        <h3 class="sxChartTitle" id={"#{@id}-title"}>{@title}</h3>
        <span :if={@subtitle} class="sxChartSub">{@subtitle}</span>
      </figcaption>
      <div :if={@has_data} class="sxChartBody" style={"--sx-h: #{@height}px"}>
        <div class="sxYAxis" aria-hidden="true">
          <span :for={tick <- @y_ticks}>{tick}</span>
        </div>
        <div class="sxPlotWrap">
          <div
            class="sxPlot"
            data-sx-plot
            tabindex="0"
            role="group"
            aria-label={@title <> ". " <> dgettext("sales", "Arrow keys show the values of a period; the table below lists all values.")}
          >
            <svg
              :if={@kind == :line}
              class="sxSvg"
              viewBox="0 0 100 100"
              preserveAspectRatio="none"
              aria-hidden="true"
              focusable="false"
            >
              <%= for s <- @lines, run <- s.runs do %>
                <path
                  d={run.d}
                  class={["sxLine", run.dashed && "sxDashed", run.previous && "sxPrevious"]}
                  style={"--sx-c: var(--chart-#{s.color})"}
                  vector-effect="non-scaling-stroke"
                />
              <% end %>
            </svg>
            <div :if={@kind == :bars} class="sxBars" aria-hidden="true">
              <div :for={col <- @columns} class="sxCol" style={"width: #{@col_width}%"}>
                <span
                  :for={bar <- col}
                  class={["sxBar", bar.incomplete && "sxIncomplete", bar.zero && "sxZero"]}
                  style={"height: #{bar.height}%; --sx-c: var(--chart-#{bar.color})"}
                ></span>
              </div>
            </div>
            <span :for={m <- @marker_marks} class="sxMarker" style={"left: #{m.x}%"} title={m.label} aria-hidden="true"></span>
            <span
              :for={dot <- @dots}
              class="sxDot"
              style={"left: #{dot.x}%; top: #{dot.y}%; --sx-c: var(--chart-#{dot.color})"}
              aria-hidden="true"
            ></span>
            <span class="sxCross" data-sx-cross hidden aria-hidden="true"></span>
            <div class="sxTip" data-sx-tip role="status" hidden></div>
          </div>
          <div class="sxXAxis" aria-hidden="true">
            <span :for={tick <- @x_ticks} style={"left: #{tick.x}%"} class={tick.edge}>{tick.label}</span>
          </div>
        </div>
      </div>
      <p :if={!@has_data} class="sxChartEmpty">{dgettext("sales", "No data in this period.")}</p>
      <div :if={@has_data and @legend} class="sxLegend">
        <span :for={s <- @series}>
          <i class="sxKey" style={"--sx-c: var(--chart-#{s.color})"} aria-hidden="true"></i>{s.label}
        </span>
        <span :if={@has_previous}>
          <i class="sxKey sxKeyDashed" aria-hidden="true"></i>{@previous_label || dgettext("sales", "Comparison period")}
        </span>
        <span :if={@marker_marks != []}><i class="sxKeyMarker" aria-hidden="true"></i>{dgettext(
          "sales",
          "Release (store sync)"
        )}</span>
        <span :if={@has_incomplete}>
          <i class="sxKey sxKeyDashed" aria-hidden="true"></i>{@incomplete_label ||
            dgettext(
              "sales",
              "Incomplete period (not all days imported)"
            )}
        </span>
      </div>
      <div :if={@has_data} class="ixSrOnly">
        <table>
          <caption>{@title}</caption>
          <thead>
            <tr>
              <th scope="col">{dgettext("sales", "Period")}</th>
              <%= for s <- @series do %>
                <th scope="col">{s.label}</th>
                <th :if={s[:previous]} scope="col">
                  {s.label} ({@previous_label || dgettext("sales", "Comparison period")})
                </th>
              <% end %>
              <th :if={@marker_marks != []} scope="col">{dgettext("sales", "Releases")}</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={row <- @table_rows}>
              <th scope="row">{row.label}</th>
              <%= for cell <- row.cells do %>
                <td>{cell}</td>
              <% end %>
              <td :if={@marker_marks != []}>{row.releases}</td>
            </tr>
          </tbody>
        </table>
      </div>
    </figure>
    """
  end

  defp prepare_chart(assigns) do
    n = length(assigns.buckets)
    series = Enum.map(assigns.series, &normalize_series(&1, n))
    numbers = Enum.flat_map(series, fn s -> Enum.filter(s.values ++ (s.previous || []), &finite?/1) end)
    has_data = n > 0 and Enum.any?(series, fn s -> Enum.any?(s.values, &finite?/1) end)
    format = series |> List.first(%{}) |> Map.get(:format, :int)

    {ymin, ymax} = y_range(numbers, assigns.y_min, assigns.y_max, format, assigns.kind)

    geometry = %{
      n: n,
      ymin: ymin,
      ymax: ymax,
      y_of: fn v -> (1 - (v - ymin) / (ymax - ymin)) * 100 end,
      x_of: fn i -> x_position(i, n, assigns.kind) end
    }

    marker_marks =
      for m <- assigns.markers,
          m.index in 0..max(n - 1, 0),
          do: %{x: fixed(geometry.x_of.(m.index)), label: m.label, index: m.index}

    has_previous = Enum.any?(series, & &1.previous)
    has_incomplete = Enum.any?(assigns.buckets, &incomplete?/1)
    drawn = has_data and %{series: series, assigns: assigns, geometry: geometry}

    assign(
      assigns,
      Map.merge(
        %{
          series: series,
          has_data: has_data,
          has_previous: has_previous,
          has_incomplete: has_incomplete,
          legend: length(series) >= 2 or has_previous or marker_marks != [] or has_incomplete,
          y_ticks: Enum.map([ymax, (ymin + ymax) / 2, ymin], &tick(&1, format, assigns.locale)),
          x_ticks: x_ticks(assigns.buckets, assigns.granularity, assigns.locale, geometry.x_of),
          lines: if(drawn && assigns.kind == :line, do: line_shapes(drawn), else: []),
          dots:
            if(drawn && assigns.kind == :line,
              do: Enum.flat_map(series, &dots(&1, geometry.x_of, geometry.y_of)),
              else: []
            ),
          columns: if(drawn && assigns.kind == :bars, do: bar_columns(drawn), else: []),
          col_width: if(n > 0, do: fixed(100 / n), else: 100),
          marker_marks: marker_marks
        },
        text_alternatives(assigns, series)
      )
    )
  end

  defp normalize_series(s, n) do
    s
    |> Map.put(:values, pad(Enum.map(s.values, &to_number/1), n))
    |> Map.put(:previous, s[:previous] && pad(Enum.map(s.previous, &to_number/1), n))
  end

  defp line_shapes(%{series: series, assigns: assigns, geometry: g}) do
    Enum.flat_map(series, fn s ->
      current = %{color: s.color, runs: runs(s.values, assigns.buckets, g.x_of, g.y_of, false)}

      previous =
        if s.previous,
          do: [%{color: s.color, runs: runs(s.previous, assigns.buckets, g.x_of, g.y_of, true)}],
          else: []

      [current | previous]
    end)
  end

  defp bar_columns(%{series: series, assigns: assigns, geometry: g}) do
    span = g.ymax - g.ymin

    for {bucket, i} <- Enum.with_index(assigns.buckets) do
      for s <- series, v = Enum.at(s.values, i), finite?(v) do
        %{
          color: s.color,
          height: fixed(clamp((v - g.ymin) / span * 100, 0, 100)),
          incomplete: incomplete?(bucket),
          zero: v <= g.ymin
        }
      end
    end
  end

  # The hover data (JSON for the hook) and the screen-reader table: the same formatted values the chart shows.
  defp text_alternatives(assigns, series) do
    locale = assigns.locale
    labels = Enum.map(assigns.buckets, &bucket_label(&1, assigns.granularity, locale))
    marker_by_index = Enum.group_by(assigns.markers, & &1.index, & &1.label)
    previous_label = assigns.previous_label || dgettext("sales", "Comparison period")
    cell = fn value, s -> format_cell(value, s[:format] || :int, locale) end

    json =
      Jason.encode!(%{
        kind: Atom.to_string(assigns.kind),
        labels: labels,
        series:
          for s <- series do
            %{
              label: s.label,
              color: "var(--chart-#{s.color})",
              values: Enum.map(s.values, &cell.(&1, s)),
              previous: s.previous && Enum.map(s.previous, &cell.(&1, s)),
              previousLabel: previous_label
            }
          end,
        markers: Map.new(marker_by_index, fn {k, v} -> {Integer.to_string(k), v} end)
      })

    table_rows =
      for {label, i} <- Enum.with_index(labels) do
        cells =
          Enum.flat_map(series, fn s ->
            current = cell.(Enum.at(s.values, i), s)
            if s.previous, do: [current, cell.(Enum.at(s.previous, i), s)], else: [current]
          end)

        %{label: label, cells: cells, releases: marker_by_index |> Map.get(i, []) |> Enum.join(", ")}
      end

    %{json: json, table_rows: table_rows}
  end

  defp format_cell(nil, _format, _locale), do: nil
  defp format_cell(value, format, locale), do: fmt(value, format, locale)

  defp pad(list, n) when length(list) >= n, do: Enum.take(list, n)
  defp pad(list, n), do: list ++ List.duplicate(nil, n - length(list))

  defp finite?(v), do: is_number(v)

  defp incomplete?(bucket), do: Map.get(bucket, :complete) == false

  defp clamp(v, lo, hi), do: v |> max(lo) |> min(hi)

  defp fixed(number), do: :erlang.float_to_binary(number * 1.0, decimals: 2)

  defp x_position(_i, n, _kind) when n <= 1, do: 50.0
  defp x_position(i, n, :bars), do: (i + 0.5) / n * 100
  defp x_position(i, n, _kind), do: i / (n - 1) * 100

  defp y_range(numbers, y_min, y_max, format, kind) do
    top = Enum.max([0.0 | numbers])
    lo = to_number(y_min) || 0.0

    hi =
      case to_number(y_max) do
        nil -> nice_max(top, format, kind)
        fixed_max -> fixed_max
      end

    hi = if hi <= lo, do: lo + 1.0, else: hi
    {lo, hi}
  end

  defp nice_max(top, _format, _kind) when top <= 0, do: 1.0

  defp nice_max(top, format, _kind) do
    exp = :math.floor(:math.log10(top))
    base = :math.pow(10, exp)
    frac = top / base

    nice =
      cond do
        frac <= 1 -> 1
        frac <= 2 -> 2
        frac <= 2.5 and format != :int -> 2.5
        frac <= 4 -> 4
        frac <= 5 -> 5
        true -> 10
      end

    nice * base
  end

  defp tick(value, :int, locale) do
    if value == Float.round(value, 0), do: Format.int(value, locale), else: Format.num(value, locale, 1)
  end

  defp tick(value, format, locale), do: fmt(value, format, locale)

  defp x_ticks([], _granularity, _locale, _x_of), do: []

  defp x_ticks(buckets, granularity, locale, x_of) do
    n = length(buckets)

    indices =
      if n <= 5,
        do: Enum.to_list(0..(n - 1)),
        else: Enum.uniq(for q <- [0, 0.25, 0.5, 0.75, 1], do: round((n - 1) * q))

    for i <- indices do
      %{
        x: fixed(x_of.(i)),
        label: tick_label(Enum.at(buckets, i), granularity, locale),
        edge:
          cond do
            n > 1 and i == 0 -> "sxTickStart"
            n > 1 and i == n - 1 -> "sxTickEnd"
            true -> nil
          end
      }
    end
  end

  # Consecutive numeric points form a polyline; a segment that ends in an incomplete bucket is dashed.
  defp runs(values, buckets, x_of, y_of, previous?) do
    {runs, _prev} =
      values
      |> Enum.with_index()
      |> Enum.reduce({[], nil}, fn
        {v, _i}, {runs, _prev} when not is_number(v) ->
          {runs, nil}

        {v, i}, {runs, nil} ->
          {runs, {x_of.(i), y_of.(v)}}

        {v, i}, {runs, prev} ->
          point = {x_of.(i), y_of.(v)}
          dashed = incomplete?(Enum.at(buckets, i, %{}))

          runs =
            case runs do
              [%{dashed: ^dashed, points: [^prev | _] = pts} = run | rest] -> [%{run | points: [point | pts]} | rest]
              _ -> [%{dashed: dashed, points: [point, prev]} | runs]
            end

          {runs, point}
      end)

    runs
    |> Enum.reverse()
    |> Enum.map(fn run ->
      d =
        run.points
        |> Enum.reverse()
        |> Enum.with_index()
        |> Enum.map_join(" ", fn {{x, y}, idx} -> "#{if idx == 0, do: "M", else: "L"}#{fixed(x)},#{fixed(y)}" end)

      %{d: d, dashed: run.dashed, previous: previous?}
    end)
  end

  # The newest point of a series and points without a numeric neighbour get a dot (a line cannot show them).
  defp dots(series, x_of, y_of) do
    values = series.values
    last = last_index(values)

    values
    |> Enum.with_index()
    |> Enum.filter(fn {v, i} -> finite?(v) and (i == last or isolated?(values, i)) end)
    |> Enum.map(fn {v, i} -> %{x: fixed(x_of.(i)), y: fixed(y_of.(v)), color: series.color} end)
  end

  defp isolated?(values, i) do
    not (i > 0 and finite?(Enum.at(values, i - 1))) and not finite?(Enum.at(values, i + 1))
  end

  defp last_index(values) do
    values
    |> Enum.with_index()
    |> Enum.filter(fn {v, _} -> finite?(v) end)
    |> List.last()
    |> case do
      {_v, i} -> i
      nil -> nil
    end
  end

  # ------------------------------------------------------------------------------------------------ bars list

  attr :rows, :list, required: true, doc: "[%{key, label, value (number|nil), display, share (0..1|nil), sub}]"
  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :limit, :integer, default: 8

  @doc "Horizontal bars (thin meters) for the largest rows of a breakdown; the full table sits next to it."
  def bar_rows(assigns) do
    assigns = assign(assigns, shown: Enum.take(assigns.rows, assigns.limit))

    ~H"""
    <ol class="sxBarRows" id={@id} aria-label={@title}>
      <li :for={row <- @shown} class="sxBarRow">
        <span class="sxBarName" title={row.label}>{row.label}</span>
        <span class="sxBarValue"><strong>{row.display}</strong><small :if={row[:sub]}>{row.sub}</small></span>
        <.meter value={row.share || 0} max={1} tone="accent" />
      </li>
    </ol>
    """
  end

  @doc "Share of the largest value as bar share (0..1), `nil` when nothing to compare."
  def bar_share(value, max) when is_number(value) and is_number(max) and max > 0, do: min(1.0, value / max)
  def bar_share(_value, _max), do: nil
end
