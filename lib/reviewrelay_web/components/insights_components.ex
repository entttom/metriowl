defmodule ReviewRelayWeb.InsightsComponents do
  @moduledoc """
  Server-rendered chart and layout primitives of the analytics/insights pages (port of
  `src/components/insights/Charts.tsx`, prefix `ix`, styles in `assets/css/insights.css`) and the analytics tabs
  (`AnalyticsOverview.tsx`, `AnalyticsReports.tsx`). No client JS; every chart is `role="img"` with a text label.
  """
  use ReviewRelayWeb, :html

  alias ReviewRelayWeb.Format

  @day 86_400_000

  # ------------------------------------------------------------------ tones

  @doc "Badge classes of a tone."
  def tone_class("good"), do: "badge good"
  def tone_class("warn"), do: "badge warn"
  def tone_class("bad"), do: "badge bad"
  def tone_class(_), do: "badge"

  @doc "Severity / signal → tone (critical/hold/regression = bad, warning = warn, stable/clear/verified = good)."
  def severity_tone(value) do
    v = String.downcase(to_string(value || ""))

    cond do
      v in ~w(critical bad hold regression error failed block urgent) -> "bad"
      v in ~w(warning warn high pending monitoring investigating in_progress acknowledged) -> "warn"
      v in ~w(stable good clear verified fixed resolved shipped active current sent) -> "good"
      true -> "neutral"
    end
  end

  # ------------------------------------------------------------------ primitives

  attr :tone, :string, default: "neutral"
  attr :title, :string, default: nil
  slot :inner_block, required: true

  def pill(assigns) do
    ~H"""
    <span class={tone_class(@tone) <> " ixPill"} title={@title}>{render_slot(@inner_block)}</span>
    """
  end

  @doc "Signed delta chip; `positive_is_good` flips the colour semantics."
  attr :value, :any, default: nil
  attr :text, :string, required: true
  attr :positive_is_good, :boolean, default: true
  attr :label, :string, default: nil

  def delta(assigns) do
    value = assigns.value

    if not is_number(value) or assigns.text == "—" do
      ~H|<span class="ixDelta ixDeltaFlat">—</span>|
    else
      dir =
        cond do
          abs(value) < 1.0e-9 -> :flat
          value > 0 -> :up
          true -> :down
        end

      good = if dir == :flat, do: nil, else: dir == :up == assigns.positive_is_good

      assigns =
        assign(assigns,
          class:
            case good do
              nil -> "ixDelta ixDeltaFlat"
              true -> "ixDelta ixDeltaGood"
              false -> "ixDelta ixDeltaBad"
            end,
          arrow: %{up: "▲", down: "▼", flat: "■"}[dir]
        )

      ~H"""
      <span class={@class} aria-label={if @label, do: "#{@label}: #{@text}"}><span aria-hidden="true">{@arrow}</span> {@text}</span>
      """
    end
  end

  attr :label, :string, required: true
  attr :value, :any, required: true
  attr :unit, :string, default: nil
  attr :comparison, :string, default: nil
  attr :href, :string, default: nil
  attr :tone, :string, default: nil
  attr :id, :string, default: nil
  slot :delta
  slot :spark
  slot :foot

  def kpi_tile(assigns) do
    assigns =
      assign(assigns,
        class:
          "ixKpi" <>
            if(assigns.tone in [nil, "neutral"], do: "", else: " ixKpi-#{assigns.tone}") <>
            if(assigns.href, do: " ixKpiLink", else: "")
      )

    ~H"""
    <.link :if={@href} class={@class} navigate={@href} id={@id}>
      <.kpi_body {assigns} />
    </.link>
    <div :if={!@href} class={@class} id={@id}>
      <.kpi_body {assigns} />
    </div>
    """
  end

  defp kpi_body(assigns) do
    ~H"""
    <span class="ixKpiLabel">{@label}</span>
    <div class="ixKpiValueRow">
      <span class="ixKpiValue">{@value}<span :if={@unit} class="ixKpiUnit">{@unit}</span></span>
      <span :if={@spark != []} class="ixKpiSpark">{render_slot(@spark)}</span>
    </div>
    <div :if={@delta != [] or @comparison} class="ixKpiDelta">
      {render_slot(@delta)}<span :if={@comparison} class="ixKpiCompare">{@comparison}</span>
    </div>
    <div :if={@foot != []} class="ixKpiFoot">{render_slot(@foot)}</div>
    """
  end

  attr :label, :string, required: true
  slot :inner_block, required: true

  def kpi_row(assigns) do
    ~H"""
    <section class="ixKpiRow" aria-label={@label}>{render_slot(@inner_block)}</section>
    """
  end

  @doc "Sparkline over a numeric series; nil entries create gaps."
  attr :values, :list, required: true
  attr :label, :string, required: true
  attr :tone, :string, default: "accent"
  attr :width, :integer, default: 112
  attr :height, :integer, default: 32
  attr :area, :boolean, default: true
  attr :min, :any, default: nil
  attr :max, :any, default: nil

  def sparkline(assigns) do
    finite = Enum.filter(assigns.values, &is_number/1)

    if length(finite) < 2 do
      ~H|<span class="ixSparkEmpty" role="img" aria-label={@label}>—</span>|
    else
      assigns = assign(assigns, spark_paths(assigns, finite))

      ~H"""
      <svg
        class={"ixSpark ixTone-#{@tone}"}
        viewBox={"0 0 #{@width} #{@height}"}
        width={@width}
        height={@height}
        role="img"
        aria-label={@label}
        preserveAspectRatio="none"
      >
        <path :if={@area_path} class="ixSparkArea" d={@area_path} />
        <path :for={d <- @segments} class="ixSparkLine" d={d} vector-effect="non-scaling-stroke" />
        <circle class="ixSparkDot" cx={@dot_x} cy={@dot_y} r="2.5" />
      </svg>
      """
    end
  end

  defp spark_paths(assigns, finite) do
    %{values: values, width: width, height: height} = assigns
    lo = assigns.min || Enum.min(finite)
    hi = assigns.max || Enum.max(finite)
    span = if hi - lo == 0, do: 1, else: hi - lo
    step = if length(values) > 1, do: width / (length(values) - 1), else: width
    pad = 3
    y = fn v -> pad + (height - pad * 2) * (1 - (v - lo) / span) end

    {segments, current} =
      values
      |> Enum.with_index()
      |> Enum.reduce({[], ""}, fn
        {v, i}, {segments, current} when is_number(v) ->
          {segments, current <> "#{if current == "", do: "M", else: " L"}#{fixed1(i * step)},#{fixed1(y.(v))}"}

        _, {segments, ""} ->
          {segments, ""}

        _, {segments, current} ->
          {[current | segments], ""}
      end)

    segments = Enum.reverse(if current == "", do: segments, else: [current | segments])
    indexed = values |> Enum.with_index() |> Enum.filter(fn {v, _} -> is_number(v) end)
    {last, last_index} = List.last(indexed)
    {_, first_index} = List.first(indexed)

    area_path =
      if assigns.area and length(segments) == 1,
        do: "#{hd(segments)} L#{fixed1(last_index * step)},#{height} L#{fixed1(first_index * step)},#{height} Z",
        else: nil

    %{segments: segments, area_path: area_path, dot_x: last_index * step, dot_y: y.(last)}
  end

  defp fixed1(n), do: :erlang.float_to_binary(n * 1.0, decimals: 1)

  @doc "Stacked column chart with legend and a visually hidden data table."
  attr :buckets, :list, required: true, doc: "[%{label, values: %{key => n}, note}]"
  attr :segments, :list, required: true, doc: "[%{key, label, tone}]"
  attr :title, :string, required: true
  attr :caption, :string, required: true
  attr :height, :integer, default: 132
  attr :value_label, :string, required: true

  def stacked_columns(assigns) do
    totals =
      Enum.map(assigns.buckets, fn b -> Enum.reduce(assigns.segments, 0, &(&2 + Map.get(b.values, &1.key, 0))) end)

    max = Enum.max([1 | totals])
    count = length(assigns.buckets)
    assigns = assign(assigns, rows: Enum.zip(assigns.buckets, totals) |> Enum.with_index(), max: max, count: count)

    ~H"""
    <figure class="ixColumns">
      <div class="ixColumnsPlot" style={"height: #{@height}px"} role="img" aria-label={"#{@title}. #{@caption}"}>
        <div class="ixColumnsGrid" aria-hidden="true"><span>{@max}</span><span>{round(@max / 2)}</span><span>0</span></div>
        <div class="ixColumnsBars" aria-hidden="true">
          <div
            :for={{{b, total}, _i} <- @rows}
            class="ixColumn"
            title={"#{b.label}: #{total} #{@value_label}#{if b[:note], do: " · #{b.note}", else: ""}"}
          >
            <div class="ixColumnStack" style={"height: #{total / @max * 100}%"}>
              <%= for seg <- @segments, (v = Map.get(b.values, seg.key, 0)) > 0 do %>
                <span class={"ixSeg ixTone-#{seg.tone}"} style={"flex-grow: #{v}"}></span>
              <% end %>
            </div>
          </div>
        </div>
      </div>
      <div class="ixColumnsAxis" aria-hidden="true">
        <span :for={{{b, _total}, i} <- @rows}>{if rem(i, 2) == 0 or @count <= 8, do: b.label, else: ""}</span>
      </div>
      <figcaption class="ixLegend">
        <span :for={seg <- @segments}><i class={"ixSwatch ixTone-#{seg.tone}"} aria-hidden="true"></i>{seg.label}</span>
      </figcaption>
      <table class="ixSrOnly">
        <caption>{@title}</caption>
        <thead>
          <tr>
            <th scope="col">{@caption}</th>
            <th :for={s <- @segments} scope="col">{s.label}</th>
            <th scope="col">{@value_label}</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={{{b, total}, _i} <- @rows}>
            <th scope="row">{b.label}</th>
            <td :for={s <- @segments}>{Map.get(b.values, s.key, 0)}</td>
            <td>{total}</td>
          </tr>
        </tbody>
      </table>
    </figure>
    """
  end

  @doc "Inline horizontal meter (0..max)."
  attr :value, :any, required: true
  attr :max, :any, default: 1
  attr :tone, :string, default: "accent"
  attr :label, :string, default: nil

  def meter(assigns) do
    value = assigns.value
    max = assigns.max

    share =
      if is_number(value) and is_number(max) and max > 0, do: (value / max) |> max(0) |> min(1), else: 0

    assigns = assign(assigns, share: share)

    ~H"""
    <span
      class={"ixMeter ixTone-#{@tone}"}
      role={if @label, do: "img"}
      aria-label={@label}
      aria-hidden={if @label, do: nil, else: "true"}
    ><span style={"width: #{@share * 100}%"}></span></span>
    """
  end

  @doc "Row of coloured cells (e.g. versions over time by signal)."
  attr :cells, :list, required: true, doc: "[%{key, tone, title}]"
  attr :label, :string, required: true

  def heat_strip(assigns) do
    ~H"""
    <span :if={@cells != []} class="ixHeat" role="img" aria-label={@label}>
      <span :for={c <- @cells} class={"ixHeatCell ixTone-#{c.tone}"} title={c.title}></span>
    </span>
    """
  end

  attr :title, :string, required: true
  attr :description, :string, default: nil
  attr :count, :integer, default: nil
  attr :count_tone, :string, default: nil
  attr :id, :string, default: nil
  attr :level, :integer, default: 2
  slot :actions

  def section_head(assigns) do
    ~H"""
    <div class="ixSectionHead">
      <div class="ixSectionTitle">
        <h2 :if={@level == 2} id={@id}>
          {@title}<span :if={@count != nil} class={tone_class(@count_tone) <> " ixCount"}>{@count}</span>
        </h2>
        <h3 :if={@level != 2} id={@id}>
          {@title}<span :if={@count != nil} class={tone_class(@count_tone) <> " ixCount"}>{@count}</span>
        </h3>
        <p :if={@description}>{@description}</p>
      </div>
      <div :if={@actions != []} class="ixSectionActions">{render_slot(@actions)}</div>
    </div>
    """
  end

  attr :title, :string, required: true
  attr :body, :string, default: nil
  attr :compact, :boolean, default: false
  slot :action
  slot :inner_block

  def ix_empty(assigns) do
    ~H"""
    <div class={["emptyState", @compact && "ixEmptyCompact"]}>
      <h3>{@title}</h3>
      <p :if={@body || @inner_block != []}>{@body}{render_slot(@inner_block)}</p>
      <div :if={@action != []} class="inline">{render_slot(@action)}</div>
    </div>
    """
  end

  @doc "Collapsible secondary block."
  attr :open, :boolean, default: false
  attr :class, :string, default: nil
  slot :summary, required: true
  slot :meta
  slot :inner_block, required: true

  def disclosure(assigns) do
    ~H"""
    <details class={["ixDisclosure", @class]} open={@open}>
      <summary>
        <span class="ixDisclosureTitle">{render_slot(@summary)}</span>
        <span :if={@meta != []} class="ixDisclosureMeta">{render_slot(@meta)}</span>
      </summary>
      <div class="ixDisclosureBody">{render_slot(@inner_block)}</div>
    </details>
    """
  end

  # ------------------------------------------------------------------ Auswertung › Überblick

  @doc "KPIs, what needs attention, volume & sentiment, rating distribution, apps compared, topics/versions/territories."
  attr :ov, :map, required: true
  attr :locale, :string, required: true

  def overview(%{ov: %{data: %{metrics: %{total: 0}}}} = assigns) do
    ~H"""
    <.ix_empty
      title={
        if @ov.app_rows != [],
          do: dgettext("insights", "No reviews to analyze yet"),
          else: dgettext("insights", "No apps connected yet")
      }
      body={
        cond do
          @ov.app_rows != [] ->
            dgettext(
              "insights",
              "Once reviews have been synchronized, metrics, charts and detected trends will appear here."
            )

          @ov.is_admin ->
            dgettext(
              "insights",
              "Connect an App Store or Google Play source to import reviews – the setup guides you through it."
            )

          true ->
            dgettext("insights", "An administrator first needs to connect a store and share apps with you.")
        end
      }
    >
      <:action>
        <.link :if={@ov.is_admin} class="button" navigate="/onboarding">{dgettext("insights", "Open setup")}</.link>
        <.link :if={!@ov.is_admin} class="button secondary sm" navigate="/reviews">{dgettext("insights", "Open reviews")}</.link>
      </:action>
    </.ix_empty>
    """
  end

  def overview(assigns) do
    assigns = assign(assigns, overview_values(assigns.ov, assigns.locale))

    ~H"""
    <.kpi_row label={dgettext("insights", "Key metrics")}>
      <.kpi_tile
        label={dgettext("insights", "Avg. rating")}
        value={Format.rating(@cur.average_rating, @locale)}
        unit="★"
        comparison={@comparison}
      >
        <:delta><.delta value={@rating_delta} text={Format.signed(@rating_delta, @locale)} label={@comparison} /></:delta>
        <:spark>
          <.sparkline
            values={@spark_avg}
            min={1}
            max={5}
            tone={if is_number(@rating_delta) and @rating_delta < -0.2, do: "bad", else: "accent"}
            label={dgettext("insights", "Average rating over time")}
          />
        </:spark>
        <:foot>
          {dgettext("insights", "All time")} <strong>{Format.rating(@metrics.average_rating, @locale)}★</strong>
        </:foot>
      </.kpi_tile>
      <.kpi_tile
        label={dgettext("insights", "New reviews")}
        value={Format.int(@cur.total, @locale)}
        comparison={@comparison}
      >
        <:delta>
          <.delta
            value={@volume_change}
            text={if @volume_change == nil, do: "—", else: Format.signed_pct(@volume_change, @locale)}
            label={@comparison}
          />
        </:delta>
        <:spark>
          <.sparkline values={@spark_counts} min={0} label={dgettext("insights", "Review volume over time")} />
        </:spark>
        <:foot>{dgettext("insights", "All time")} <strong>{Format.int(@metrics.total, @locale)}</strong></:foot>
      </.kpi_tile>
      <.kpi_tile
        label={dgettext("insights", "Share of 1–2★")}
        value={Format.pct(@cur_low, @locale)}
        comparison={@comparison}
        tone={if is_number(@cur_low) and @cur_low >= 0.35, do: "warn"}
      >
        <:delta>
          <.delta value={@low_delta} text={Format.pp(@low_delta, @locale)} positive_is_good={false} label={@comparison} />
        </:delta>
        <:spark>
          <.sparkline
            values={@spark_low}
            min={0}
            max={1}
            tone="bad"
            label={dgettext("insights", "Share of negative ratings over time")}
          />
        </:spark>
        <:foot>{dgettext("insights", "%{count} negative reviews in period", count: @cur.low)}</:foot>
      </.kpi_tile>
      <.kpi_tile
        label={dgettext("insights", "Response rate")}
        value={if @cur.total > 0, do: Format.pct(@cur.response_rate, @locale), else: "—"}
        comparison={@comparison}
        href="/reviews?scope=overdue"
        tone={if @metrics.overdue > 0, do: "bad"}
      >
        <:delta><.delta value={@response_delta} text={Format.pp(@response_delta, @locale)} label={@comparison} /></:delta>
        <:foot>
          {dgettext("insights", "Avg. response time")} <strong>{Format.hours(@cur.avg_response_hours, @locale)}</strong>
          ·
          <strong :if={@metrics.overdue > 0} class="ixDeltaBad">{dgettext("insights", "%{count} overdue",
            count: @metrics.overdue
          )}</strong><span :if={@metrics.overdue == 0}>{dgettext("insights", "none overdue")}</span>
        </:foot>
      </.kpi_tile>
    </.kpi_row>

    <section class="ixAttention" aria-labelledby="ix-attention">
      <div class="ixAttentionHead">
        <h2 id="ix-attention">
          {dgettext("insights", "Needs attention")}<span
            :if={@attention_count > 0}
            class={"badge #{@attention_tone} ixCount"}
          >{@attention_count}</span>
        </h2>
      </div>
      <ul :if={@attention_count > 0} class="ixRows">
        <li :if={@metrics.overdue > 0} class="ixRow">
          <div class="ixRowMain">
            <div class="ixRowTitle">
              <.pill tone="bad">{dgettext("insights", "SLA")}</.pill>
              <.link navigate="/reviews?scope=overdue">{dgettext("insights", "%{count} reviews past their response SLA",
                count: @metrics.overdue
              )}</.link>
            </div>
            <div class="ixRowMeta">
              <span>{dgettext("insights", "%{count} open in total", count: @metrics.open)}</span>
              <span>{dgettext("insights", "Avg. time to response")} {Format.hours(@metrics.avg_response_hours, @locale)}</span>
            </div>
          </div>
          <div class="ixRowSide">
            <.link class="button secondary sm" navigate="/reviews?scope=overdue">{dgettext("insights", "Open overdue")}</.link>
          </div>
        </li>
        <.trend_row :for={trend <- Enum.take(@trends, 3)} trend={trend} with_action={true} />
        <li :if={length(@trends) > 3} class="ixRow">
          <.disclosure class="plain">
            <:summary>{dgettext("insights", "Show %{count} more signals", count: length(@trends) - 3)}</:summary>
            <ul class="ixRows"><.trend_row :for={trend <- Enum.drop(@trends, 3)} trend={trend} with_action={false} /></ul>
          </.disclosure>
        </li>
      </ul>
      <div :if={@attention_count == 0} class="ixAttentionAllClear">
        <.pill tone="good">{dgettext("insights", "All clear")}</.pill>{dgettext(
          "insights",
          "No SLA breaches and no notable deterioration or topic spike."
        )}
      </div>
    </section>

    <div class="ixSplit">
      <section class="ixCard" aria-labelledby="volume">
        <.section_head
          id="volume"
          title={dgettext("insights", "Volume & sentiment")}
          description={
            if @ov.period == 7,
              do: dgettext("insights", "Reviews per day, last 14 days."),
              else: dgettext("insights", "Reviews per week, last %{count} weeks.", count: @ov.bucket_count)
          }
        />
        <.stacked_columns
          height={168}
          buckets={@chart_buckets}
          title={dgettext("insights", "Reviews by rating")}
          caption={if @ov.period == 7, do: dgettext("insights", "Day"), else: dgettext("insights", "Week of")}
          value_label={dgettext("insights", "reviews")}
          segments={[
            %{key: :neg, label: "1–2★", tone: "bad"},
            %{key: :mid, label: "3★", tone: "neutral"},
            %{key: :pos, label: "4–5★", tone: "good"}
          ]}
        />
      </section>
      <section class="ixCard" aria-labelledby="distribution">
        <.section_head
          id="distribution"
          title={dgettext("insights", "Rating distribution")}
          description={dgettext("insights", "All visible reviews.")}
        />
        <div class="ixDist" role="list" aria-label={dgettext("insights", "Rating distribution")}>
          <div
            :for={row <- Enum.reverse(@metrics.rating_counts)}
            class="ixDistRow"
            role="listitem"
            aria-label={
              dgettext("insights", "%{rating} stars: %{count} reviews (%{share})",
                rating: row.rating,
                count: Format.int(row.count, @locale),
                share: Format.pct(share(row.count, @metrics.total), @locale)
              )
            }
          >
            <span aria-hidden="true">{row.rating} ★</span>
            <.meter value={share(row.count, @metrics.total)} tone={rating_tone(row.rating)} />
            <strong aria-hidden="true">{Format.int(row.count, @locale)}</strong>
            <small aria-hidden="true">{Format.pct(share(row.count, @metrics.total), @locale)}</small>
          </div>
        </div>
      </section>
    </div>

    <section :if={length(@ov.app_rows) > 1} class="ixCard flush" aria-labelledby="apps-compared">
      <.section_head
        id="apps-compared"
        title={dgettext("insights", "Apps compared")}
        description={
          dgettext("insights", "Last %{period} days; open and overdue reviews overall; average-rating trend over 8 weeks.",
            period: @ov.period
          )
        }
      />
      <div class="ixTableWrap tableWrap">
        <table class="ixTable wide">
          <caption class="ixSrOnly">{dgettext("insights", "Apps compared")}</caption>
          <thead>
            <tr>
              <th scope="col">App</th>
              <th scope="col" class="num">{dgettext("insights", "Reviews")}</th>
              <th scope="col" class="num">Ø ★</th>
              <th scope="col" class="num">{dgettext("insights", "Change")}</th>
              <th scope="col" class="num">1–2★</th>
              <th scope="col" class="num">{dgettext("insights", "Open")}</th>
              <th scope="col" class="num">{dgettext("insights", "Overdue")}</th>
              <th scope="col">{dgettext("insights", "Avg. ★ last 8 weeks")}</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={row <- @per_app}>
              <th scope="row">
                <.link navigate={"/reviews?app=#{URI.encode_www_form(row.app.id)}"}>{row.app.name}</.link>
                <small :if={row.incidents > 0}>
                  <.link navigate="/intelligence?tab=incidents">
                    {if row.incidents == 1,
                      do: dgettext("insights", "1 active incident"),
                      else: dgettext("insights", "%{count} active incidents", count: row.incidents)}
                  </.link>
                </small>
              </th>
              <td class="num">{Format.int(row.count, @locale)}</td>
              <td class="num">{Format.rating(row.avg, @locale)}</td>
              <td class="num"><.delta value={row.delta} text={Format.signed(row.delta, @locale)} /></td>
              <td class="num">{Format.pct(row.low, @locale)}</td>
              <td class="num">{Format.int(row.open, @locale)}</td>
              <td class="num">
                <.pill :if={row.overdue > 0} tone="bad">{Format.int(row.overdue, @locale)}</.pill>
                <span :if={row.overdue == 0} class="ixMuted">0</span>
              </td>
              <td>
                <.sparkline
                  values={row.history}
                  min={1}
                  max={5}
                  label={
                    dgettext("insights", "Weekly average rating for %{app}: ", app: row.app.name) <>
                      Enum.map_join(row.history, ", ", &if(&1 == nil, do: "—", else: Format.rating(&1, @locale)))
                  }
                />
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </section>

    <div class="ixGrid3">
      <section class="ixCard">
        <.section_head title={dgettext("insights", "Top topics")} level={3} />
        <ul :if={@metrics.label_counts != []} class="ixBarList">
          <li :for={{name, count} <- Enum.take(@metrics.label_counts, 10)} class="ixBarRow">
            <span class="ixBarLabel">{name}</span>
            <span class="ixBarValue"><strong>{Format.int(count, @locale)}</strong></span>
            <.meter value={count} max={@max_label} />
          </li>
        </ul>
        <.ix_empty
          :if={@metrics.label_counts == []}
          compact
          title={dgettext("insights", "No labels yet")}
          body={dgettext("insights", "Labels come from classification or manual tagging.")}
        />
      </section>
      <section class="ixCard">
        <.section_head title={dgettext("insights", "App versions")} level={3} />
        <ul :if={@metrics.version_stats != []} class="ixBarList">
          <li :for={row <- Enum.take(@metrics.version_stats, 10)} class="ixBarRow">
            <span class="ixBarLabel">{version_label(row.version)}</span>
            <span class="ixBarValue"><strong>{Format.int(row.count, @locale)}</strong>
            · Ø {Format.rating(row.average_rating, @locale)}★</span>
            <.meter value={row.count} max={@max_version} tone={version_tone(row.average_rating)} />
          </li>
        </ul>
        <.ix_empty :if={@metrics.version_stats == []} compact title={dgettext("insights", "No version mapping")} />
        <p :if={@metrics.unmapped_versions > 0} class="ixMuted ixFootnote">
          {dgettext("insights", "%{count} reviews without a mapped version", count: @metrics.unmapped_versions)}
        </p>
      </section>
      <section class="ixCard">
        <.section_head title={dgettext("insights", "Territories")} level={3} />
        <ul :if={@metrics.territories != []} class="ixBarList">
          <li :for={{territory, count} <- Enum.take(@metrics.territories, 10)} class="ixBarRow">
            <span class="ixBarLabel">{territory}</span>
            <span class="ixBarValue"><strong>{Format.int(count, @locale)}</strong>
            · {Format.pct(count / @metrics.total, @locale)}</span>
            <.meter value={count} max={@max_territory} />
          </li>
        </ul>
        <.ix_empty :if={@metrics.territories == []} compact title={dgettext("insights", "No territory data")} />
      </section>
    </div>
    """
  end

  attr :trend, :map, required: true
  attr :with_action, :boolean, default: false

  defp trend_row(assigns) do
    ~H"""
    <li class="ixRow">
      <div class="ixRowMain">
        <div class="ixRowTitle">
          <.pill tone={if @trend.severity == "critical", do: "bad", else: "warn"}>
            {if @trend.severity == "critical", do: dgettext("insights", "Critical"), else: dgettext("insights", "Warning")}
          </.pill><span>{@trend.title}</span>
        </div>
        <p class="ixRowText">{@trend.detail}</p>
      </div>
      <div :if={@with_action} class="ixRowSide">
        <.link class="button ghost sm" navigate={"/reviews?app=#{URI.encode_www_form(to_string(@trend.app_id))}"}>{dgettext(
          "insights",
          "View reviews"
        )}</.link>
      </div>
    </li>
    """
  end

  defp share(_count, 0), do: 0
  defp share(count, total), do: count / total

  defp rating_tone(rating) when rating <= 2, do: "bad"
  defp rating_tone(3), do: "neutral"
  defp rating_tone(_), do: "good"

  defp version_tone(avg) when avg < 3, do: "bad"
  defp version_tone(avg) when avg < 3.8, do: "warn"
  defp version_tone(_), do: "good"

  defp version_label(version) do
    Regex.replace(~r/ · (\S+)$/u, version, fn _, platform -> " · " <> Format.platform_label(platform) end)
  end

  defp overview_values(ov, locale) do
    %{metrics: metrics, cur: cur, prev: prev} = ov.data
    cur_low = if cur.total > 0, do: cur.low / cur.total, else: nil
    prev_low = if prev.total > 0, do: prev.low / prev.total, else: nil

    chart_buckets =
      ov.buckets
      |> Enum.zip(ov.data.buckets)
      |> Enum.map(fn {b, stats} ->
        avg = if stats.count > 0, do: stats.rating_sum / stats.count, else: nil

        %{
          label: Format.short_date(if(ov.bucket_days == 1, do: b.to_ms, else: b.from_ms + @day), locale),
          values: %{neg: stats.neg, mid: stats.mid, pos: stats.pos},
          note: if(avg, do: "Ø #{Format.rating(avg, locale)}★")
        }
      end)

    per_app =
      ov.app_rows
      |> Enum.map(fn app ->
        m = Map.get(ov.data.per_app, app.id, %{})
        ac = m[:avg]
        ap = m[:previous_avg]

        history =
          for i <- 0..7 do
            case Map.get(ov.weekly, {app.id, 7 - i}) do
              %{n: n, avg: avg} when n > 0 -> avg
              _ -> nil
            end
          end

        %{
          app: app,
          count: m[:count] || 0,
          avg: ac,
          delta: if(ac != nil and ap != nil, do: ac - ap),
          low: m[:low],
          open: m[:open] || 0,
          overdue: m[:overdue] || 0,
          history: history,
          incidents: Map.get(ov.incidents, app.id, 0)
        }
      end)
      |> Enum.sort_by(&{-&1.overdue, -&1.count})

    attention_count = if(metrics.overdue > 0, do: 1, else: 0) + length(ov.trends)

    %{
      metrics: metrics,
      cur: cur,
      cur_low: cur_low,
      chart_buckets: chart_buckets,
      spark_counts: Enum.map(ov.data.buckets, & &1.count),
      spark_avg: Enum.map(ov.data.buckets, &if(&1.count > 0, do: &1.rating_sum / &1.count)),
      spark_low: Enum.map(ov.data.buckets, &if(&1.count > 0, do: &1.neg / &1.count)),
      per_app: per_app,
      comparison: dgettext("insights", "vs. previous %{period} days", period: ov.period),
      rating_delta:
        if(cur.average_rating > 0 and prev.average_rating > 0, do: cur.average_rating - prev.average_rating),
      volume_change: Format.change(cur.total, prev.total),
      low_delta: if(cur_low != nil and prev_low != nil, do: cur_low - prev_low),
      response_delta: if(cur.total > 0 and prev.total > 0, do: cur.response_rate - prev.response_rate),
      max_label: Enum.max([1 | Enum.map(metrics.label_counts, &elem(&1, 1))]),
      max_territory: Enum.max([1 | Enum.map(metrics.territories, &elem(&1, 1))]),
      max_version: Enum.max([1 | Enum.map(metrics.version_stats, & &1.count)]),
      attention_count: attention_count,
      attention_tone:
        if(metrics.overdue > 0 or Enum.any?(ov.trends, &(&1.severity == "critical")), do: "bad", else: "warn"),
      trends: ov.trends
    }
  end

  # ------------------------------------------------------------------ Auswertung › Berichte

  @doc "Fix verification, weekly reports and release retrospectives."
  attr :rp, :map, required: true
  attr :locale, :string, required: true

  def reports(%{rp: %{app_rows: []}} = assigns) do
    ~H"""
    <.ix_empty
      title={dgettext("insights", "No apps available yet")}
      body={dgettext("insights", "Reports appear once apps are connected and reviews imported.")}
    >
      <:action :if={@rp.is_admin}>
        <.link class="button" navigate="/connections">{dgettext("insights", "Manage review sources")}</.link>
      </:action>
    </.ix_empty>
    """
  end

  def reports(assigns) do
    assigns = assign(assigns, report_values(assigns.rp, assigns.locale))

    ~H"""
    <div :if={@regression_text != []} class="ixCallout bad" role="status">
      <.pill tone="bad">{dgettext("insights", "Regression")}</.pill>
      <div>
        <strong>{dgettext("insights", "Fix may be incomplete")}</strong><p>{Enum.join(@regression_text, " · ")}</p>
      </div>
    </div>

    <section class="ixCard flush" aria-labelledby="fix-verification">
      <.section_head
        id="fix-verification"
        title={dgettext("insights", "Are fixes holding?")}
        count={length(@rp.issues)}
        description={dgettext("insights", "Fixed known issues and whether complaints reappear after the fix release.")}
      />
      <div :if={@rp.issues != []} class="ixTableWrap tableWrap">
        <table class="ixTable wide">
          <caption class="ixSrOnly">{dgettext("insights", "Are fixes holding?")}</caption>
          <thead>
            <tr>
              <th scope="col">{dgettext("insights", "Known issue")}</th>
              <th scope="col">{dgettext("insights", "Fixed in")}</th>
              <th scope="col">{dgettext("insights", "Verification")}</th>
              <th scope="col" class="num">{dgettext("insights", "Recurrences")}</th>
              <th scope="col">{dgettext("insights", "Last check")}</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={issue <- @rp.issues}>
              <th scope="row">{issue["title"]}<small>{Map.get(@names, issue["app_id"], issue["app_id"])}</small></th>
              <td>{issue["fixed_version"] || "—"}</td>
              <td>
                <.pill tone={verification_tone(issue["verification_status"])}>
                  {verification_label(issue["verification_status"])}
                </.pill>
              </td>
              <td class="num">{Format.int(issue["recurrence_count"] || 0, @locale)}</td>
              <td>
                {if issue["verification_checked_at"],
                  do: Format.date_time(issue["verification_checked_at"], @locale),
                  else: "—"}
              </td>
            </tr>
          </tbody>
        </table>
      </div>
      <.ix_empty
        :if={@rp.issues == []}
        title={dgettext("insights", "No fixed issues yet")}
        body={dgettext("insights", "Once a known issue is marked fixed, ReviewRelay checks whether it is reported again.")}
      >
        <:action>
          <.link class="button secondary sm" navigate="/intelligence?tab=incidents#known-issues">{dgettext(
            "insights",
            "Open known issues"
          )}</.link>
        </:action>
      </.ix_empty>
    </section>

    <div class="ixSplit even">
      <section class="ixCard" aria-labelledby="weekly-reports">
        <.section_head id="weekly-reports" title={dgettext("insights", "Weekly reports")} count={length(@weekly)} />
        <div :if={@weekly != []} class="ixDisclosureStack">
          <.disclosure :for={{r, b} <- Enum.take(@weekly, 20)}>
            <:summary>{Map.get(@names, r["app_id"]) || r["title"]}</:summary>
            <:meta>{Format.short_date(r["period_start"], @locale)} – {Format.date(r["period_end"], @locale)}</:meta>
            <dl class="ixKeyVals">
              <div>
                <dt>Reviews</dt><dd>{Format.int(get_in(b, ["ratings", "count"]) || 0, @locale)}</dd>
              </div>
              <div>
                <dt>Ø ★</dt><dd>{Format.rating(get_in(b, ["ratings", "average"]), @locale)}</dd>
              </div>
              <div>
                <dt>1–2★</dt><dd>{Format.pct(get_in(b, ["ratings", "low"]), @locale)}</dd>
              </div>
            </dl>
            <div>
              <h3 class="ixMiniHead">{dpgettext("insights", "weekly report", "Top topics")}</h3>
              <div :if={list(b["topTopics"]) != []} class="ixChips">
                <span :for={x <- Enum.take(list(b["topTopics"]), 8)} class="badge">{x["name"]} · {Format.int(
                  x["count"],
                  @locale
                )}</span>
              </div>
              <p :if={list(b["topTopics"]) == []} class="ixMuted">—</p>
            </div>
            <div>
              <h3 class="ixMiniHead">{dgettext("insights", "Feature requests")}</h3>
              <ul :if={list(b["featureRequests"]) != []} class="ixBarList">
                <li :for={x <- Enum.take(list(b["featureRequests"]), 6)} class="ixBarRow">
                  <span class="ixBarLabel">{x["title"]}</span>
                  <span class="ixBarValue">{Format.int(x["demand_score"], @locale)}</span>
                  <.meter
                    value={x["demand_score"] || 0}
                    max={100}
                    tone={demand_tone(x["demand_score"] || 0)}
                    label={dgettext("insights", "Demand %{score} of 100", score: Format.int(x["demand_score"], @locale))}
                  />
                </li>
              </ul>
              <p :if={list(b["featureRequests"]) == []} class="ixMuted">—</p>
            </div>
          </.disclosure>
        </div>
        <.ix_empty
          :if={@weekly == []}
          compact
          title={dgettext("insights", "No weekly reports yet")}
          body={dgettext("insights", "Weekly reports are created automatically by the weekly analysis run.")}
        />
      </section>
      <section class="ixCard" aria-labelledby="release-retros">
        <.section_head
          id="release-retros"
          title={dgettext("insights", "Release retrospectives")}
          count={length(@postmortems)}
        />
        <div :if={@postmortems != []} class="ixDisclosureStack">
          <.disclosure :for={{r, b} <- Enum.take(@postmortems, 25)}>
            <:summary>
              <.pill tone={severity_tone(b["signal"] || "stable")}>{ReviewRelayWeb.UILabels.severity_label(b["signal"] || "stable", @locale)}</.pill>{Map.get(
                @names,
                r["app_id"]
              ) || "App"} · {b["version"] || "—"}
            </:summary>
            <:meta :if={b["previousVersion"]}>
              <.delta value={b["averageDelta"]} text={Format.signed(b["averageDelta"], @locale)} />
            </:meta>
            <dl class="ixKeyVals">
              <div>
                <dt>Reviews</dt><dd>{Format.int(b["count"] || 0, @locale)}</dd>
              </div>
              <div>
                <dt>Ø ★</dt><dd>{Format.rating(b["averageRating"], @locale)}</dd>
              </div>
              <div>
                <dt>1–2★</dt><dd>{Format.pct(b["lowRatingShare"], @locale)}</dd>
              </div>
              <div :if={b["previousVersion"]}>
                <dt>{dgettext("insights", "vs %{version}", version: b["previousVersion"])}</dt>
                <dd>{Format.signed(b["averageDelta"], @locale)}</dd>
              </div>
            </dl>
            <div :if={list(b["incidents"]) != []}>
              <h3 class="ixMiniHead">Incidents</h3>
              <div class="ixChips">
                <span :for={x <- list(b["incidents"])} class="badge">{x["title"]} · {Format.int(x["review_count"], @locale)}</span>
              </div>
            </div>
          </.disclosure>
        </div>
        <.ix_empty
          :if={@postmortems == []}
          compact
          title={dgettext("insights", "No release retrospectives yet")}
          body={dgettext("insights", "A retrospective is created once a new version has enough reviews.")}
        />
      </section>
    </div>

    <div class="ixCallout ixCalloutInfo">
      <div>
        <strong>{dgettext("insights", "Feature requests by demand")}</strong>
        <p>
          {dgettext(
            "insights",
            "Grouped feature requests with demand score and roadmap status now live under Customer feedback."
          )}
        </p>
      </div>
      <.link class="button secondary sm" navigate="/feedback?tab=features">{dgettext("insights", "Open feature requests")}</.link>
    </div>
    """
  end

  defp list(value) when is_list(value), do: value
  defp list(_), do: []

  defp report_body(report, locale),
    do: report["body_json"] |> ReviewRelay.Insights.SQL.decode(%{}) |> ReviewRelayWeb.IntelI18n.value(locale)

  defp verification_tone("verified"), do: "good"
  defp verification_tone("regression"), do: "bad"
  defp verification_tone(v) when v in ["monitoring", "pending"], do: "warn"
  defp verification_tone(_), do: "neutral"

  defp verification_label("verified"), do: dgettext("insights", "Verified")
  defp verification_label("regression"), do: dpgettext("insights", "verification", "Regression")
  defp verification_label("monitoring"), do: dgettext("insights", "Monitoring")
  defp verification_label("pending"), do: dgettext("insights", "Pending")
  defp verification_label(nil), do: dgettext("insights", "Not checked yet")
  defp verification_label("not_checked"), do: dgettext("insights", "Not checked yet")
  defp verification_label(value), do: ReviewRelayWeb.UILabels.humanize(value)

  defp demand_tone(score) when score >= 80, do: "bad"
  defp demand_tone(score) when score >= 60, do: "warn"
  defp demand_tone(_), do: "accent"

  defp report_values(rp, locale) do
    names = Map.new(rp.app_rows, &{&1.id, &1.name})

    with_body = fn type ->
      rp.reports |> Enum.filter(&(&1["type"] == type)) |> Enum.map(&{&1, report_body(&1, locale)})
    end

    weekly = with_body.("weekly_voc")
    postmortems = with_body.("release_postmortem")

    latest_management =
      rp.reports
      |> Enum.filter(&(&1["type"] == "management_summary" and &1["app_id"] != nil))
      |> Enum.reduce(%{}, fn r, acc -> Map.put_new(acc, r["app_id"], r) end)

    regressions =
      Enum.flat_map(rp.app_rows, fn app ->
        case Map.get(latest_management, app.id) do
          nil ->
            []

          r ->
            r
            |> report_body(locale)
            |> Map.get("fixRegressions")
            |> list()
            |> Enum.map(&"#{app.name}: #{to_string((is_map(&1) && &1["title"]) || "")}")
        end
      end)
      |> Enum.reject(&String.ends_with?(&1, ": "))

    issue_regressions =
      rp.issues
      |> Enum.filter(&(&1["verification_status"] == "regression"))
      |> Enum.map(&"#{Map.get(names, &1["app_id"], "")}: #{&1["title"]}")

    %{
      names: names,
      weekly: weekly,
      postmortems: postmortems,
      regression_text: Enum.uniq(regressions ++ issue_regressions)
    }
  end

  # ------------------------------------------------------------------ Auswertung › Team & KI-Kosten

  @doc "Review process per user and estimated AI cost (admins)."
  attr :team, :map, required: true
  attr :locale, :string, required: true

  def team(assigns) do
    assigns =
      assign(assigns,
        body: assigns.team.report && ReviewRelay.Insights.SQL.decode(assigns.team.report["body_json"], %{})
      )

    ~H"""
    <div class="ixSplit even">
      <section class="ixCard" aria-labelledby="team-process">
        <.section_head
          id="team-process"
          title={dgettext("insights", "Team process")}
          description={dgettext("insights", "Not an employee ranking – these figures help evaluate the review process.")}
        />
        <%= cond do %>
          <% @body && list(@body["users"]) != [] -> %>
            <div class="ixTableWrap tableWrap">
              <table class="ixTable">
                <caption class="ixSrOnly">{dgettext("insights", "Team process")}</caption>
                <thead>
                  <tr>
                    <th scope="col">{dgettext("insights", "User")}</th>
                    <th scope="col" class="num">{dgettext("insights", "Published")}</th>
                    <th scope="col" class="num">{dgettext("insights", "AI drafts")}</th>
                    <th scope="col" class="num">{dgettext("insights", "Manual")}</th>
                    <th scope="col" class="num">{dgettext("insights", "Overrides")}</th>
                  </tr>
                </thead>
                <tbody>
                  <tr :for={x <- list(@body["users"])}>
                    <th scope="row">{x["displayName"]}</th>
                    <td class="num">{Format.int(x["published"] || 0, @locale)}</td>
                    <td class="num">{Format.int(x["aiDrafts"] || 0, @locale)}</td>
                    <td class="num">{Format.int(x["manualDrafts"] || 0, @locale)}</td>
                    <td class="num">{Format.int(x["overrides"] || 0, @locale)}</td>
                  </tr>
                </tbody>
              </table>
            </div>
          <% @body -> %>
            <.ix_empty compact title={dgettext("insights", "No activity in this period")} />
          <% true -> %>
            <.ix_empty
              compact
              title={dgettext("insights", "No team report yet")}
              body={dgettext("insights", "The report is created during the next analysis run.")}
            />
        <% end %>
      </section>
      <section class="ixCard" aria-labelledby="ai-cost">
        <.section_head
          id="ai-cost"
          title={dgettext("insights", "AI cost")}
          description={dgettext("insights", "Estimated from the configured model prices.")}
        />
        <dl class="ixKeyVals">
          <div>
            <dt>{dgettext("insights", "This month")}</dt>
            <dd>
              {Format.money(@team.cost.month.estimated_cost_usd, @locale)}<br />
              <small>
                {dgettext("insights", "%{calls} calls · %{tokens} tokens",
                  calls: Format.int(@team.cost.month.calls, @locale),
                  tokens: Format.int(@team.cost.month.total_tokens, @locale)
                )}
              </small>
            </dd>
          </div>
          <div>
            <dt>{dgettext("insights", "All time")}</dt>
            <dd>
              {Format.money(@team.cost.all_time.estimated_cost_usd, @locale)}<br />
              <small>{dgettext("insights", "%{calls} calls", calls: Format.int(@team.cost.all_time.calls, @locale))}</small>
            </dd>
          </div>
        </dl>
        <.disclosure :if={@team.cost.by_operation != []} class="plain">
          <:summary>{dgettext("insights", "By operation")}</:summary>
          <:meta>{Format.int(length(@team.cost.by_operation), @locale)}</:meta>
          <div class="ixTableWrap tableWrap">
            <table class="ixTable">
              <caption class="ixSrOnly">{dgettext("insights", "AI cost by operation")}</caption>
              <thead>
                <tr>
                  <th scope="col">{dgettext("insights", "Operation")}</th>
                  <th scope="col" class="num">{dgettext("insights", "Calls")}</th>
                  <th scope="col" class="num">Tokens</th>
                  <th scope="col" class="num">USD</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={x <- @team.cost.by_operation}>
                  <th scope="row">{ReviewRelayWeb.UILabels.humanize(x.operation)}</th>
                  <td class="num">{Format.int(x.calls, @locale)}</td>
                  <td class="num">{Format.int(x.tokens, @locale)}</td>
                  <td class="num">{Format.money(x.cost, @locale)}</td>
                </tr>
              </tbody>
            </table>
          </div>
        </.disclosure>
        <p class="ixMuted ixFootnote">
          {dgettext("insights", "Manage the cost limit and model prices in the AI settings.")}
          <.link navigate="/openai">{dgettext("insights", "Open AI settings")}</.link>
        </p>
      </section>
    </div>
    """
  end
end
