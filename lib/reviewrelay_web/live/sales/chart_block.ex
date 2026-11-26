defmodule ReviewRelayWeb.SalesLive.ChartBlock do
  @moduledoc """
  The configurable chart block (`ReviewRelay.Sales.Charts`) on `/sales` and on the personal overview: header with
  total and change, currency switch (per-currency mode), the server-drawn chart (stacked bars, lines, stacked area or
  weekday pattern) with release markers, average rating and 1-star spikes, a legend whose entries hide and show a
  series (`chart_toggle`), and the detail of a clicked period (`chart_day`, `chart_day_close`).

  Hover and keyboard tooltips come from the `SalesChart` hook (`data-chart`); a click on a period pushes the event
  named in `data-day-event`. The events are handled by the page (`ReviewRelayWeb.SalesLive.Overview`,
  `ReviewRelayWeb.DashboardLive`).
  """
  use ReviewRelayWeb, :html

  import ReviewRelayWeb.SalesComponents, only: [money: 3, bucket_label: 3, range_label: 3, signed_pct: 2]

  alias ReviewRelay.Sales.Charts
  alias ReviewRelayWeb.Format

  # ------------------------------------------------------------------------------------------------ names

  @doc "Name of a measure."
  def metric_name("earnings"), do: dpgettext("sales", "income", "Earnings")
  def metric_name("refunds"), do: dgettext("sales", "Refunds")
  def metric_name("units_sold"), do: dgettext("sales", "Units sold")
  def metric_name("downloads"), do: dgettext("sales", "Downloads")
  def metric_name("installs"), do: dgettext("sales", "Installs (Google Play)")
  def metric_name("new_subscriptions"), do: dgettext("sales", "New subscriptions")
  def metric_name("active_subscriptions"), do: dgettext("sales", "Active subscriptions")
  def metric_name("cancellations"), do: dgettext("sales", "Cancelled subscriptions")
  def metric_name("mrr"), do: dgettext("sales", "Monthly recurring revenue (MRR)")
  def metric_name("earnings_per_download"), do: dgettext("sales", "Earnings per download")
  def metric_name("earnings_per_user"), do: dgettext("sales", "Earnings per active user")
  def metric_name(other), do: to_string(other)

  @doc "Name of a split dimension (\"by …\")."
  def split_name("none"), do: dgettext("sales", "No split")
  def split_name("app"), do: dgettext("sales", "By app")
  def split_name("store"), do: dgettext("sales", "By store")
  def split_name("country"), do: dgettext("sales", "By country")
  def split_name("kind"), do: dgettext("sales", "By type")
  def split_name("product"), do: dgettext("sales", "By product")
  def split_name(other), do: to_string(other)

  @doc "Name of a display."
  def display_name("bars"), do: dgettext("sales", "Stacked bars")
  def display_name("lines"), do: dgettext("sales", "Lines")
  def display_name("area"), do: dgettext("sales", "Area")
  def display_name("weekday"), do: dgettext("sales", "By weekday")
  def display_name(other), do: to_string(other)

  @doc "Labels of the chart settings for the block settings form."
  def setting_name("metric"), do: dgettext("sales", "Measure")
  def setting_name("split"), do: dgettext("sales", "Split")
  def setting_name("display"), do: dgettext("sales", "Display")
  def setting_name("granularity"), do: dgettext("sales", "Interval")
  def setting_name("top"), do: dgettext("sales", "Show")
  def setting_name("compare"), do: dgettext("sales", "Comparison")
  def setting_name("releases"), do: dgettext("sales", "Releases")
  def setting_name("rating"), do: dgettext("sales", "Average rating")
  def setting_name("ones"), do: dgettext("sales", "1-star spikes")
  def setting_name("values"), do: dgettext("sales", "Values in the bars")
  def setting_name("period"), do: dgettext("sales", "Period")
  def setting_name(other), do: other

  @doc "Label of a chart setting value."
  def setting_label("metric", value), do: metric_name(value)
  def setting_label("split", value), do: split_name(value)
  def setting_label("display", value), do: display_name(value)
  def setting_label("granularity", "auto"), do: dgettext("sales", "Like the filter")
  def setting_label("granularity", "day"), do: dgettext("sales", "Day")
  def setting_label("granularity", "week"), do: dgettext("sales", "Week")
  def setting_label("granularity", "month"), do: dgettext("sales", "Month")
  def setting_label("top", n) when is_integer(n), do: dgettext("sales", "Top %{count} + rest", count: n)
  def setting_label("compare", "none"), do: dgettext("sales", "No comparison")
  def setting_label("compare", "previous_period"), do: dgettext("sales", "Previous period")
  def setting_label("compare", "previous_year"), do: dgettext("sales", "Previous year")
  def setting_label(key, "on") when key in ~w(releases rating ones values), do: dgettext("sales", "On")
  def setting_label(key, "off") when key in ~w(releases rating ones values), do: dgettext("sales", "Off")
  def setting_label("period", n) when is_integer(n), do: dgettext("sales", "Last %{count} days", count: n)
  def setting_label(_key, value), do: to_string(value)

  @doc """
  Allowed values per chart setting for a block (`settings` = its current settings): splits and displays follow the
  measure, money measures only for financial actors, the period only on the overview (`home?`).
  """
  def setting_options(settings, financial?, amounts, home?) do
    spec = Charts.spec(settings, financial?, amounts)
    {_all, _default} = Map.fetch!(Charts.settings_spec(), "metric")

    base = %{
      "metric" => Charts.metrics_for(financial?),
      "split" => Charts.splits_for(spec.metric, amounts),
      "display" => Charts.displays_for(spec.metric)
    }

    keys =
      ~w(metric split display granularity top compare values releases rating ones) ++
        if(home?, do: ["period"], else: [])

    Map.new(keys, fn key ->
      {allowed, _default} = Map.fetch!(Charts.settings_spec(), key)
      {key, Map.get(base, key, allowed)}
    end)
  end

  @doc "Title of a chart block from its settings (measure and split)."
  def title(settings) do
    metric = Map.get(settings || %{}, "metric", "earnings")
    split = Map.get(settings || %{}, "split", "app")

    if split in [nil, "none"],
      do: metric_name(metric),
      else: "#{metric_name(metric)} · #{split_name(split)}"
  end

  @doc "Label of a series."
  def series_label(%{type: :rest, count: count}), do: dgettext("sales", "Rest (%{count})", count: count)
  def series_label(%{type: :rest}), do: dgettext("sales", "Rest")
  def series_label(%{key: "unknown"}), do: dgettext("sales", "Unknown")
  def series_label(%{type: :app, label: nil}), do: dgettext("sales", "Unknown app")
  def series_label(%{type: :store, key: "apple"}), do: "App Store"
  def series_label(%{type: :store, key: "google_play"}), do: "Google Play"
  def series_label(%{type: :kind, key: "subscription"}), do: dgettext("sales", "Subscriptions")
  def series_label(%{type: :kind, key: "iap"}), do: dgettext("sales", "In-app purchases")
  def series_label(%{type: :kind, key: "app"}), do: dgettext("sales", "App purchases")
  def series_label(%{type: :kind}), do: dgettext("sales", "Other")
  def series_label(%{type: :total, metric: metric}), do: metric_name(metric)
  def series_label(%{label: label}) when is_binary(label) and label != "", do: label
  def series_label(%{key: key}), do: key

  @doc "A value of a chart formatted for its measure."
  def value(nil, _data, _locale), do: "—"

  def value(number, %{money?: true, currency: currency}, locale) when is_binary(currency),
    do: money(number, locale, currency)

  def value(number, %{metric: metric}, locale) when metric in ~w(earnings_per_download earnings_per_user),
    do: Format.num(number, locale, 2)

  def value(number, _data, locale), do: Format.int(round(number * 1.0), locale)

  # ------------------------------------------------------------------------------------------------ block

  attr :id, :string, required: true
  attr :block_id, :string, required: true
  attr :data, :map, required: true
  attr :locale, :string, required: true
  attr :detail, :map, default: nil
  attr :height, :integer, default: 200
  attr :href, :string, default: nil, doc: "link to the full view (overview: /sales)"

  @doc "The chart block: header, chart, legend, layers, detail."
  def chart_block(assigns) do
    data = assigns.data
    visible = Enum.reject(data.series, & &1.hidden)

    assigns =
      assign(assigns,
        visible: visible,
        has_data: data.buckets != [] and Enum.any?(data.totals, &is_number/1),
        change: change(data.total, data.previous_total),
        leftover: Enum.sort_by(data.leftover, fn {c, _} -> c end),
        title: title(%{"metric" => data.spec.metric, "split" => data.spec.split})
      )

    ~H"""
    <section class="sxChartBlock" id={@id} aria-labelledby={"#{@id}-title"}>
      <header class="sxChartBlockHead">
        <div>
          <h2 class="sxChartBlockTitle" id={"#{@id}-title"}>
            <.link :if={@href} navigate={@href}>{@title}</.link>
            <span :if={!@href}>{@title}</span>
          </h2>
          <p class="sxChartBlockSub">{subtitle(@data, @locale)}</p>
        </div>
        <div :if={@data.total} class="sxChartBlockTotal">
          <strong>
            {value(@data.total, @data, @locale)}
            <span :for={{currency, amount} <- @leftover} class="sxLeftover">
              + {money(amount, @locale, currency)}
            </span>
          </strong>
          <small :if={@change} class={["sxChange", @change > 0 && "up", @change < 0 && "down"]}>
            {signed_pct(@change, @locale)} {compare_text(@data.spec.compare)}
          </small>
        </div>
      </header>

      <div
        :if={length(@data.currencies) > 1}
        class="sxSegment sxCurrencySwitch"
        role="group"
        aria-label={dgettext("sales", "Currency")}
      >
        <button
          :for={currency <- @data.currencies}
          type="button"
          class={["sxSegmentBtn", currency == @data.currency && "active"]}
          phx-click="chart_currency"
          phx-value-block={@block_id}
          phx-value-currency={currency}
          aria-pressed={to_string(currency == @data.currency)}
        >
          {currency}
        </button>
      </div>

      <%= if @has_data do %>
        <.plot id={"#{@id}-plot"} block_id={@block_id} data={@data} visible={@visible} locale={@locale} height={@height} />
      <% else %>
        <p class="sxChartEmpty">{empty_text(@data)}</p>
      <% end %>

      <div :if={@data.series != [] and (length(@data.series) > 1 or @data.previous)} class="sxLegend sxLegendToggle">
        <button
          :for={s <- @data.series}
          :if={length(@data.series) > 1}
          type="button"
          class={["sxLegendBtn", s.hidden && "off"]}
          phx-click="chart_toggle"
          phx-value-block={@block_id}
          phx-value-key={s.key}
          aria-pressed={to_string(!s.hidden)}
          title={if s.hidden, do: dgettext("sales", "Show"), else: dgettext("sales", "Hide")}
        >
          <i class="sxKey" style={"--sx-c: var(--chart-#{s.color})"} aria-hidden="true"></i>
          {series_label(Map.put(s, :metric, @data.metric))}
        </button>
        <span :if={@data.previous}>
          <i class="sxKey sxKeyDashed" aria-hidden="true"></i>{compare_text(@data.spec.compare)}
        </span>
        <span :if={@data.refunds && Enum.any?(@data.refunds, &(is_number(&1) and &1 > 0))}>
          <i class="sxKey sxKeyRefund" aria-hidden="true"></i>{dgettext("sales", "Refunds (below the line)")}
        </span>
        <span :if={@data.rating}><i class="sxKey sxKeyRating" aria-hidden="true"></i>{dgettext(
          "sales",
          "Average rating (1–5)"
        )}</span>
        <span :if={@data.markers != []}><i class="sxKeyMarker" aria-hidden="true"></i>{dgettext("sales", "Release")}</span>
        <span :if={@data.ones != []}><i class="sxKeySpike" aria-hidden="true">!</i>{dgettext("sales", "Many 1-star reviews")}</span>
      </div>

      <.detail_panel :if={@detail} detail={@detail} data={@data} block_id={@block_id} locale={@locale} />
    </section>
    """
  end

  defp subtitle(data, locale) do
    period =
      case data.buckets do
        [%{date: from} | _] ->
          last = List.last(data.buckets)
          range_label(from, last.period_end, locale)

        [%{weekday: _} | _] ->
          dgettext("sales", "Average per weekday")

        _ ->
          nil
      end

    money =
      cond do
        not data.money? -> nil
        data.amounts == "payouts" -> dgettext("sales", "payouts")
        data.currency -> data.currency
        true -> nil
      end

    [period, money] |> Enum.reject(&is_nil/1) |> Enum.join(" · ")
  end

  defp compare_text("previous_year"), do: dgettext("sales", "vs. previous year")
  defp compare_text(_), do: dgettext("sales", "vs. previous period")

  defp empty_text(%{money?: true, currency: nil}), do: dgettext("sales", "No earnings in this period.")
  defp empty_text(_), do: dgettext("sales", "No data in this period.")

  defp change(current, previous) when is_number(current) and is_number(previous) and previous != 0,
    do: (current - previous) / abs(previous)

  defp change(_current, _previous), do: nil

  # ------------------------------------------------------------------------------------------------ plot

  attr :id, :string, required: true
  attr :block_id, :string, required: true
  attr :data, :map, required: true
  attr :visible, :list, required: true
  attr :locale, :string, required: true
  attr :height, :integer, required: true

  defp plot(assigns) do
    assigns = assign(assigns, geometry(assigns.data, assigns.visible, assigns.locale))

    ~H"""
    <figure
      class="sxChart"
      id={@id}
      phx-hook="SalesChart"
      data-chart={@json}
      data-day-event={if @clickable, do: "chart_day"}
      data-block={@block_id}
    >
      <div class="sxChartBody" style={"--sx-h: #{@height}px"}>
        <div class="sxYAxis" aria-hidden="true">
          <span :for={tick <- @y_ticks}>{tick}</span>
        </div>
        <div class="sxPlotWrap">
          <div
            class={["sxPlot", @clickable && "sxPlotClickable"]}
            data-sx-plot
            tabindex="0"
            role="group"
            aria-label={
              dgettext(
                "sales",
                "Chart. Arrow keys show the values of a period, Enter opens its details; the table below lists all values."
              )
            }
          >
            <svg class="sxSvg" viewBox="0 0 100 100" preserveAspectRatio="none" aria-hidden="true" focusable="false">
              <line
                :if={@zero > 0 and @zero < 100}
                x1="0"
                x2="100"
                y1={@zero}
                y2={@zero}
                class="sxZeroLine"
                vector-effect="non-scaling-stroke"
              />
              <rect
                :for={r <- @rects}
                x={r.x}
                y={r.y}
                width={r.w}
                height={r.h}
                class={["sxRect", r.refund && "sxRefund"]}
                style={"--sx-c: var(--chart-#{r.color})"}
              />
              <path :for={a <- @areas} d={a.d} class="sxArea" style={"--sx-c: var(--chart-#{a.color})"} />
              <path
                :for={l <- @lines}
                d={l.d}
                class={["sxLine", l.previous && "sxPrevious", l.rating && "sxRatingLine"]}
                style={"--sx-c: var(--chart-#{l.color})"}
                vector-effect="non-scaling-stroke"
              />
            </svg>
            <span :for={m <- @marker_marks} class="sxMarker" style={"left: #{m.x}%"} title={m.label} aria-hidden="true"></span>
            <span
              :for={l <- @bar_labels}
              class="sxBarLabel"
              style={"left: #{l.x}%; top: #{l.y}%"}
              data-sx-label
              data-w={l.w}
              data-h={l.h}
              aria-hidden="true"
            >{l.text}</span>
            <span
              :for={t <- @bar_totals}
              class="sxBarTotal"
              style={"left: #{t.x}%; top: #{t.y}%"}
              data-sx-label
              data-w={t.w}
              data-h="100"
              aria-hidden="true"
            >{t.text}</span>
            <span :for={s <- @spikes} class="sxSpike" style={"left: #{s.x}%"} title={s.label} aria-hidden="true">!</span>
            <span class="sxCross" data-sx-cross hidden aria-hidden="true"></span>
            <div class="sxTip" data-sx-tip role="status" hidden></div>
          </div>
          <div class="sxXAxis" aria-hidden="true">
            <span :for={tick <- @x_ticks} style={"left: #{tick.x}%"} class={tick.edge}>{tick.label}</span>
          </div>
        </div>
        <div :if={@data.rating} class="sxYAxis sxYAxisRight" aria-hidden="true">
          <span>5★</span><span>3★</span><span>1★</span>
        </div>
      </div>
      <div class="ixSrOnly">
        <table>
          <caption>{title(%{"metric" => @data.metric, "split" => @data.spec.split})}</caption>
          <thead>
            <tr>
              <th scope="col">{dgettext("sales", "Period")}</th>
              <th :for={s <- @visible} scope="col">{series_label(Map.put(s, :metric, @data.metric))}</th>
              <th :if={length(@visible) > 1} scope="col">{dgettext("sales", "Total")}</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={{label, i} <- Enum.with_index(@labels)}>
              <th scope="row">{label}</th>
              <td :for={s <- @visible}>{value(Enum.at(s.values, i), @data, @locale)}</td>
              <td :if={length(@visible) > 1}>{value(Enum.at(@data.totals, i), @data, @locale)}</td>
            </tr>
          </tbody>
        </table>
      </div>
    </figure>
    """
  end

  defp geometry(data, visible, locale) do
    n = length(data.buckets)
    display = data.spec.display
    bars? = display in ~w(bars weekday)
    stacked? = display in ~w(bars weekday area)

    stacks =
      for i <- 0..(n - 1)//1 do
        visible |> Enum.map(&(Enum.at(&1.values, i) || 0)) |> Enum.filter(&(&1 > 0)) |> Enum.sum()
      end

    line_values = Enum.flat_map(visible, fn s -> Enum.filter(s.values, &is_number/1) end)
    previous_values = Enum.filter(data.previous || [], &is_number/1)
    refunds = if bars?, do: data.refunds || [], else: []
    refund_max = refunds |> Enum.filter(&is_number/1) |> Enum.max(fn -> 0 end)

    top =
      ([if(stacked?, do: Enum.max([0 | stacks]), else: Enum.max([0 | line_values]))] ++ previous_values)
      |> Enum.max()

    totals? = (data.spec[:values] && bars?) and length(visible) > 1
    # Room above the tallest bar for its bold total.
    ymax = nice(if(totals?, do: top * 1.12, else: top))
    ymin = if refund_max > 0, do: -nice(refund_max), else: min(0.0, Enum.min([0 | line_values]) * 1.0)
    span = ymax - ymin
    y_of = fn v -> (1 - (v - ymin) / span) * 100 end
    w = if n > 0, do: 100 / n, else: 100
    x_of = fn i -> if bars?, do: (i + 0.5) * w, else: if(n <= 1, do: 50.0, else: i / (n - 1) * 100) end

    rects =
      if bars? do
        stacked_rects(visible, n, w, y_of) ++ refund_rects(refunds, w, y_of)
      else
        []
      end

    areas = if display == "area", do: area_paths(visible, n, x_of, y_of), else: []

    lines =
      if(display == "lines",
        do: Enum.map(visible, &%{d: svg_path(&1.values, x_of, y_of), color: &1.color, previous: false, rating: false}),
        else: []
      ) ++
        if(data.previous,
          do: [%{d: svg_path(data.previous, x_of, y_of), color: 0, previous: true, rating: false}],
          else: []
        ) ++
        if(data.rating,
          do: [
            %{
              d: svg_path(data.rating, x_of, fn r -> 95 - (r - 1) / 4 * 90 end),
              color: 6,
              previous: false,
              rating: true
            }
          ],
          else: []
        )

    labels = Enum.map(data.buckets, &label(&1, data.granularity, locale))

    %{
      rects: rects,
      bar_labels:
        if(data.spec[:values] && bars?,
          do:
            rects
            |> Enum.reject(& &1.refund)
            |> Enum.map(&%{x: &1.center_x, y: &1.center_y, w: &1.w, h: &1.h, text: bar_value(&1.value, data, locale)}),
          else: []
        ),
      bar_totals:
        if(totals?,
          do:
            stacks
            |> Enum.with_index()
            |> Enum.filter(fn {v, _i} -> v > 0 end)
            |> Enum.map(fn {v, i} ->
              %{x: fixed(x_of.(i)), y: fixed(y_of.(v)), w: fixed(w * 0.98), text: bar_value(v, data, locale)}
            end),
          else: []
        ),
      areas: areas,
      lines: Enum.reject(lines, &(&1.d == "")),
      zero: fixed(y_of.(0)),
      y_ticks: [ymax, (ymax + max(ymin, 0)) / 2, ymin] |> Enum.uniq() |> Enum.map(&tick(&1, data, locale)),
      x_ticks: x_ticks(labels, x_of, data.granularity, data.buckets, locale),
      marker_marks: Enum.map(data.markers, &%{x: fixed(x_of.(&1.index)), label: &1.label}),
      spikes:
        Enum.map(
          data.ones,
          &%{x: fixed(x_of.(&1.index)), label: dgettext("sales", "%{count} 1-star reviews", count: &1.count)}
        ),
      labels: labels,
      clickable: data.granularity != :weekday,
      json: tooltip_json(data, visible, labels, locale, bars?)
    }
  end

  defp stacked_rects(visible, n, w, y_of) do
    for i <- 0..(n - 1)//1, reduce: [] do
      acc ->
        {rects, _cum} =
          Enum.reduce(visible, {acc, 0.0}, fn s, {rs, cum} ->
            v = Enum.at(s.values, i)

            if is_number(v) and v > 0 do
              top = y_of.(cum + v)
              bottom = y_of.(cum)

              rect = %{
                x: fixed(i * w + w * 0.14),
                w: fixed(w * 0.72),
                y: fixed(top),
                h: fixed(max(bottom - top, 0.0)),
                color: s.color,
                refund: false,
                value: v,
                center_x: fixed(i * w + w * 0.5),
                center_y: fixed((top + bottom) / 2)
              }

              {[rect | rs], cum + v}
            else
              {rs, cum}
            end
          end)

        rects
    end
    |> Enum.reverse()
  end

  defp refund_rects(refunds, w, y_of) do
    refunds
    |> Enum.with_index()
    |> Enum.flat_map(fn
      {v, i} when is_number(v) and v > 0 ->
        [
          %{
            x: fixed(i * w + w * 0.14),
            w: fixed(w * 0.72),
            y: fixed(y_of.(0)),
            h: fixed(y_of.(-v) - y_of.(0)),
            color: 8,
            refund: true
          }
        ]

      _ ->
        []
    end)
  end

  defp area_paths(visible, n, x_of, y_of) do
    {paths, _} =
      Enum.reduce(visible, {[], List.duplicate(0.0, n)}, fn s, {acc, base} ->
        tops = Enum.zip_with(base, s.values, fn b, v -> b + if(is_number(v) and v > 0, do: v, else: 0.0) end)
        up = tops |> Enum.with_index() |> Enum.map(fn {v, i} -> {x_of.(i), y_of.(v)} end)
        down = base |> Enum.with_index() |> Enum.reverse() |> Enum.map(fn {v, i} -> {x_of.(i), y_of.(v)} end)

        d =
          (up ++ down)
          |> Enum.with_index()
          |> Enum.map_join(" ", fn {{x, y}, k} -> "#{if k == 0, do: "M", else: "L"}#{fixed(x)},#{fixed(y)}" end)

        {[%{d: d <> " Z", color: s.color} | acc], tops}
      end)

    Enum.reverse(paths)
  end

  defp svg_path(values, x_of, y_of) do
    values
    |> Enum.with_index()
    |> Enum.reduce({[], false}, fn
      {v, i}, {parts, drawing} when is_number(v) ->
        {[if(drawing, do: "L", else: "M") <> "#{fixed(x_of.(i))},#{fixed(y_of.(v))}" | parts], true}

      _, {parts, _} ->
        {parts, false}
    end)
    |> elem(0)
    |> Enum.reverse()
    |> Enum.join(" ")
  end

  defp tooltip_json(data, visible, labels, locale, bars?) do
    fmt = fn v -> if is_number(v), do: value(v, data, locale) end
    total_label = dgettext("sales", "Total")

    series =
      Enum.map(visible, fn s ->
        %{
          label: series_label(Map.put(s, :metric, data.metric)),
          color: "var(--chart-#{s.color})",
          values: Enum.map(s.values, fmt)
        }
      end) ++
        if(length(visible) > 1 and data.metric not in ~w(earnings_per_download earnings_per_user),
          do: [%{label: total_label, color: "var(--muted-strong)", values: Enum.map(data.totals, fmt)}],
          else: []
        ) ++
        if(data.previous,
          do: [%{label: compare_text(data.spec.compare), color: "var(--muted)", values: Enum.map(data.previous, fmt)}],
          else: []
        ) ++
        if(bars? and data.refunds,
          do: [%{label: dgettext("sales", "Refunds"), color: "var(--chart-8)", values: Enum.map(data.refunds, fmt)}],
          else: []
        ) ++
        if(data.rating,
          do: [
            %{
              label: dgettext("sales", "Average rating"),
              color: "var(--chart-6)",
              values: Enum.map(data.rating, &(&1 && Format.num(&1, locale, 2) <> " ★"))
            }
          ],
          else: []
        )

    markers =
      (Enum.map(data.markers, &{&1.index, &1.label}) ++
         Enum.map(data.ones, &{&1.index, dgettext("sales", "%{count} 1-star reviews", count: &1.count)}))
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Map.new(fn {k, v} -> {Integer.to_string(k), v} end)

    Jason.encode!(%{kind: if(bars?, do: "bars", else: "line"), labels: labels, series: series, markers: markers})
  end

  # A value inside a bar: whole amounts (no cents) from 10 on, counts as integers; shown only where it fits.
  defp bar_value(v, %{money?: true, currency: currency} = data, locale) when is_binary(currency) do
    if abs(v) >= 10 and data.metric not in ~w(earnings_per_download earnings_per_user),
      do: money(round(v), locale, currency) |> String.replace(~r/[,.]00(?=\D|$)/u, ""),
      else: money(v, locale, currency)
  end

  defp bar_value(v, data, locale), do: value(v, data, locale)

  defp label(%{weekday: wd}, _g, locale), do: weekday_name(wd, locale)
  defp label(bucket, g, locale), do: bucket_label(bucket, g, locale)

  defp weekday_name(wd, "en"), do: Enum.at(~w(Mon Tue Wed Thu Fri Sat Sun), wd - 1)
  defp weekday_name(wd, _), do: Enum.at(~w(Mo Di Mi Do Fr Sa So), wd - 1)

  defp x_ticks([], _x_of, _g, _buckets, _locale), do: []

  defp x_ticks(labels, x_of, :weekday, _buckets, _locale) do
    labels |> Enum.with_index() |> Enum.map(fn {l, i} -> %{x: fixed(x_of.(i)), label: l, edge: nil} end)
  end

  defp x_ticks(_labels, x_of, g, buckets, locale) do
    n = length(buckets)

    indices =
      if n <= 5, do: Enum.to_list(0..(n - 1)), else: Enum.uniq(for q <- [0, 0.25, 0.5, 0.75, 1], do: round((n - 1) * q))

    for i <- indices do
      b = Enum.at(buckets, i)

      %{
        x: fixed(x_of.(i)),
        label: short_label(b, g, locale),
        edge:
          cond do
            n > 1 and i == 0 -> "sxTickStart"
            n > 1 and i == n - 1 -> "sxTickEnd"
            true -> nil
          end
      }
    end
  end

  defp short_label(%{date: date}, :month, locale), do: ReviewRelayWeb.SalesComponents.month_label(date, locale)
  defp short_label(%{date: date}, :year, _locale), do: Integer.to_string(date.year)
  defp short_label(%{date: date}, _g, locale), do: Format.short_date(date, locale)

  # Axis labels: whole amounts from 10 on (no cents), small ratios with two decimals.
  defp tick(value, data, locale) when is_number(value) do
    cond do
      data.money? and is_binary(data.currency) and abs(value) >= 10 ->
        money(round(value), locale, data.currency) |> String.replace(~r/[,.]00(?=\D|$)/u, "")

      data.money? and is_binary(data.currency) ->
        money(value, locale, data.currency)

      true ->
        Format.int(round(value), locale)
    end
  end

  defp nice(top) when top <= 0, do: 1.0

  defp nice(top) do
    exp = :math.floor(:math.log10(top))
    base = :math.pow(10, exp)
    frac = top / base

    nice =
      cond do
        frac <= 1 -> 1
        frac <= 2 -> 2
        frac <= 2.5 -> 2.5
        frac <= 4 -> 4
        frac <= 5 -> 5
        true -> 10
      end

    nice * base
  end

  defp fixed(number), do: :erlang.float_to_binary(number * 1.0, decimals: 2)

  # ------------------------------------------------------------------------------------------------ detail

  attr :detail, :map, required: true
  attr :data, :map, required: true
  attr :block_id, :string, required: true
  attr :locale, :string, required: true

  defp detail_panel(assigns) do
    ~H"""
    <div
      class="sxChartDetail"
      id={"chart-detail-#{@block_id}"}
      role="region"
      aria-label={dgettext("sales", "Details of the period")}
    >
      <div class="sxChartDetailHead">
        <strong>
          {if @detail.from == @detail.to,
            do: Format.date(@detail.from, @locale),
            else: range_label(@detail.from, @detail.to, @locale)}
        </strong>
        <button type="button" class="button ghost sm" phx-click="chart_day_close" phx-value-block={@block_id}>
          {dgettext("sales", "Close")}
        </button>
      </div>
      <div class="sxChartDetailGrid">
        <div :for={{split, part} <- Enum.sort_by(@detail.parts, &split_order/1)} :if={part.rows != []}>
          <h3>{split_name(split)}</h3>
          <ol class="sxPlainList">
            <li :for={row <- part.rows}>
              <span>{series_label(Map.put(row, :metric, @detail.metric))}</span>
              <strong>{value(row.value, %{@data | currency: part.currency}, @locale)}</strong>
            </li>
          </ol>
        </div>
        <div>
          <h3>{dgettext("sales", "Reviews")}</h3>
          <p :if={@detail.reviews.count == 0} class="muted">{dgettext("sales", "No reviews in this period.")}</p>
          <p :if={@detail.reviews.count > 0}>
            {dgettext("sales", "%{count} reviews, average %{avg} ★, %{ones} with 1 star",
              count: @detail.reviews.count,
              avg: Format.num(@detail.reviews.average, @locale, 2),
              ones: @detail.reviews.ones
            )}
          </p>
          <ul :if={@detail.reviews.latest != []} class="sxPlainList">
            <li :for={review <- @detail.reviews.latest}>
              <.link navigate={"/reviews/#{review.id}"}>
                {String.duplicate("★", review.rating || 0)} {excerpt(review)}
              </.link>
            </li>
          </ul>
        </div>
      </div>
    </div>
    """
  end

  defp split_order({"app", _}), do: 0
  defp split_order({"country", _}), do: 1
  defp split_order(_), do: 2

  defp excerpt(%{title: title, body: body}) do
    text = if title in [nil, ""], do: body || "", else: title
    if String.length(text) > 80, do: String.slice(text, 0, 79) <> "…", else: text
  end

  @doc "Translated label of a bucket for the day detail of a chart (used by the pages)."
  def bucket_name(bucket, granularity, locale), do: label(bucket, granularity, locale)
end
