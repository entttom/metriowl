defmodule MetriOwlWeb.SalesLive.HomeBlocks do
  @moduledoc """
  The sales blocks of the personal overview `/` (`MetriOwlWeb.DashboardLive`): earnings tiles with a 30-day line
  (`MetriOwl.Sales.Home.summary/2`), the monthly goal with forecast (`Home.goal_progress/2`) and the top apps by
  earnings (`Home.top_apps/2`). Financial actors only; the page leaves the blocks out for everybody else.
  """
  use MetriOwlWeb, :html

  import MetriOwlWeb.InsightsComponents, only: [meter: 1]
  import MetriOwlWeb.SalesComponents, only: [money: 3, signed_pct: 2, month_label: 2, range_label: 3]

  alias MetriOwl.Sales.Money
  alias MetriOwlWeb.Format

  @doc "Title of a sales block of the overview."
  def title("earnings"), do: dpgettext("sales", "income", "Earnings")
  def title("goal"), do: dgettext("sales", "Monthly goal")
  def title("top_apps"), do: dgettext("sales", "Top apps by earnings")
  def title(other), do: other

  # ------------------------------------------------------------------------------------------------ earnings

  attr :summary, :map, required: true
  attr :locale, :string, required: true
  attr :today, Date, required: true, doc: "calendar day of the viewer; decides whether the day tile says \"yesterday\""

  @doc "Earnings of the last report day, the last 7 days and the month (or the payouts), with refunds and change."
  def earnings(assigns) do
    ~H"""
    <section class="sxHomeBlock" id="home-earnings" aria-labelledby="home-earnings-title">
      <div class="sxHomeHead">
        <h2 id="home-earnings-title"><.link navigate="/sales">{title("earnings")}</.link></h2>
        <span class="muted">{head_note(@summary, @locale)}</span>
      </div>
      <p :if={@summary.tiles == []} class="muted">{dgettext("sales", "No payouts imported yet.")}</p>
      <div :if={@summary.tiles != []} class="sxHomeTiles">
        <div :for={tile <- @summary.tiles} class="sxHomeTile" data-tile={tile.key}>
          <span class="sxHomeTileLabel">{tile_label(tile, @today, @locale)}</span>
          <strong class="sxHomeTileValue">{main_amount(tile.earnings, @summary.currency, @locale)}</strong>
          <span :for={{currency, amount} <- other_amounts(tile.earnings, @summary.currency)} class="sxHomeTileExtra">
            + {money(amount, @locale, currency)}
          </span>
          <span :if={change(tile, @summary.currency)} class={["sxChange", change_tone(tile, @summary.currency)]}>
            {signed_pct(change(tile, @summary.currency), @locale)} {compare_label(tile.key)}
          </span>
          <span :if={not Money.empty?(tile.refunds)} class="sxHomeTileRefund">
            {dgettext("sales", "%{amount} refunded", amount: refund_text(tile.refunds, @summary.currency, @locale))}
          </span>
        </div>
      </div>
      <.sparkline
        :if={@summary.spark != [] and @summary.currency}
        points={@summary.spark}
        currency={@summary.currency}
        locale={@locale}
      />
      <p :if={@summary.leftover && not Money.empty?(@summary.leftover)} class="sxHomeNote">
        {dgettext("sales", "Not converted: %{amounts}",
          amounts: Enum.map_join(Money.entries(@summary.leftover), ", ", fn {c, a} -> money(a, @locale, c) end)
        )}
      </p>
    </section>
    """
  end

  defp head_note(%{amounts: "payouts"}, _locale), do: dgettext("sales", "Payouts from the finance reports")

  defp head_note(summary, locale),
    do: dgettext("sales", "Report days up to %{day}", day: Format.date(summary.last_day, locale))

  # The stores report late: the last complete report day is often older than the viewer's yesterday.
  defp tile_label(%{key: "day", from: day}, today, locale) do
    if day == Date.add(today, -1),
      do: dgettext("sales", "Yesterday (%{day})", day: Format.short_date(day, locale)),
      else: dgettext("sales", "Last report day (%{day})", day: Format.short_date(day, locale))
  end

  defp tile_label(%{key: "week"}, _today, _locale), do: dgettext("sales", "Last 7 days")
  defp tile_label(%{key: "month", from: from}, _today, locale), do: month_label(from, locale)

  defp tile_label(%{key: "payout_month", from: from}, _today, locale),
    do: dgettext("sales", "Payout %{month}", month: month_label(from, locale))

  defp tile_label(%{key: "payout_previous", from: from}, _today, locale), do: month_label(from, locale)

  defp tile_label(%{key: "payout_year", from: from}, _today, _locale),
    do: dgettext("sales", "Year %{year} so far", year: from.year)

  defp compare_label("day"), do: dgettext("sales", "vs. a week earlier")
  defp compare_label("week"), do: dgettext("sales", "vs. the 7 days before")
  defp compare_label("month"), do: dgettext("sales", "vs. last month (same days)")
  defp compare_label(_), do: dgettext("sales", "vs. the month before")

  defp main_amount(money, currency, locale) do
    case {currency, money} do
      {nil, _} -> "—"
      {c, %{} = m} -> money(Map.get(m, c, Decimal.new(0)), locale, c)
      _ -> "—"
    end
  end

  defp other_amounts(nil, _currency), do: []
  defp other_amounts(money, currency), do: money |> Money.entries() |> Enum.reject(fn {c, _} -> c == currency end)

  defp refund_text(refunds, currency, locale) do
    case Map.get(refunds, currency) do
      nil -> Enum.map_join(Money.entries(refunds), ", ", fn {c, a} -> money(a, locale, c) end)
      amount -> money(amount, locale, currency)
    end
  end

  defp change(%{previous: previous, earnings: current}, currency) when is_map(previous) and is_binary(currency) do
    with %Decimal{} = now <- Map.get(current || %{}, currency),
         %Decimal{} = before <- Map.get(previous, currency),
         false <- Decimal.eq?(before, 0) do
      Decimal.to_float(Decimal.div(Decimal.sub(now, before), Decimal.abs(before)))
    else
      _ -> nil
    end
  end

  defp change(_tile, _currency), do: nil

  defp change_tone(tile, currency) do
    case change(tile, currency) do
      n when is_number(n) and n > 0 -> "up"
      n when is_number(n) and n < 0 -> "down"
      _ -> nil
    end
  end

  attr :points, :list, required: true
  attr :currency, :string, required: true
  attr :locale, :string, required: true

  defp sparkline(assigns) do
    values = Enum.map(assigns.points, & &1.value)
    top = Enum.max([0.0 | values])
    n = length(values)
    x = fn i -> if n <= 1, do: 50.0, else: i / (n - 1) * 100 end
    y = fn v -> if top > 0, do: 28 - v / top * 26, else: 28.0 end

    d =
      values
      |> Enum.with_index()
      |> Enum.map_join(" ", fn {v, i} -> "#{if i == 0, do: "M", else: "L"}#{fixed(x.(i))},#{fixed(y.(v))}" end)

    first = List.first(assigns.points)
    last = List.last(assigns.points)

    # Hover and keyboard tooltips through the `SalesChart` hook: the day and its earnings.
    json =
      Jason.encode!(%{
        kind: "line",
        labels: Enum.map(assigns.points, &Format.date(&1.date, assigns.locale)),
        series: [
          %{
            label: dpgettext("sales", "income", "Earnings"),
            color: "var(--chart-1)",
            values: Enum.map(assigns.points, &money(&1.value, assigns.locale, assigns.currency))
          }
        ],
        markers: %{}
      })

    assigns = assign(assigns, d: d, top: top, first: first, last: last, json: json)

    ~H"""
    <figure class="sxSpark" id="home-earnings-spark" phx-hook="SalesChart" data-chart={@json}>
      <div
        class="sxSparkPlot"
        data-sx-plot
        tabindex="0"
        role="group"
        aria-label={dgettext("sales", "Earnings per day, last 30 days. Arrow keys show the amount of a day.")}
      >
        <svg viewBox="0 0 100 30" preserveAspectRatio="none" aria-hidden="true" focusable="false">
          <path d={@d} class="sxSparkLine" vector-effect="non-scaling-stroke" />
        </svg>
        <span class="sxCross" data-sx-cross hidden aria-hidden="true"></span>
        <div class="sxTip" data-sx-tip role="status" hidden></div>
      </div>
      <figcaption class="sxSparkCaption">
        <span>{range_label(@first.date, @last.date, @locale)}</span>
        <span>{dgettext("sales", "Best day %{amount}", amount: money(@top, @locale, @currency))}</span>
      </figcaption>
    </figure>
    """
  end

  # ------------------------------------------------------------------------------------------------ goal

  attr :progress, :map, required: true
  attr :locale, :string, required: true
  attr :can_admin, :boolean, default: false

  @doc "Progress of the month towards the team goal, with forecast; per-app goals below."
  def goal(assigns) do
    ~H"""
    <section class="sxHomeBlock" id="home-goal" aria-labelledby="home-goal-title">
      <div class="sxHomeHead">
        <h2 id="home-goal-title">{title("goal")}</h2>
        <.link :if={@can_admin} navigate="/settings/sales/goals" class="muted">{dgettext("sales", "Set goal")}</.link>
      </div>
      <%= if is_nil(@progress.total) and @progress.apps == [] do %>
        <.empty_state
          compact
          icon="trend"
          title={dgettext("sales", "No goal set")}
          text={
            if @can_admin,
              do: dgettext("sales", "Set a monthly earnings goal for the team; progress and forecast then show up here."),
              else: dgettext("sales", "An administrator can set a monthly earnings goal for the team.")
          }
        >
          <:action :if={@can_admin}>
            <.link class="button secondary sm" navigate="/settings/sales/goals">{dgettext("sales", "Set goal")}</.link>
          </:action>
        </.empty_state>
      <% else %>
        <.goal_row :if={@progress.total} row={@progress.total} currency={@progress.currency} locale={@locale} total />
        <div :if={@progress.apps != []} class="sxGoalApps">
          <.goal_row :for={row <- @progress.apps} row={row} currency={@progress.currency} locale={@locale} />
        </div>
      <% end %>
    </section>
    """
  end

  attr :row, :map, required: true
  attr :currency, :string, required: true
  attr :locale, :string, required: true
  attr :total, :boolean, default: false

  defp goal_row(assigns) do
    ~H"""
    <div class={["sxGoalRow", @total && "sxGoalTotal"]}>
      <div class="sxGoalLine">
        <span>{if @total, do: dgettext("sales", "Team"), else: @row.name}</span>
        <strong>
          {money(@row.achieved, @locale, @currency)}
          <small>/ {money(@row.goal, @locale, @currency)}</small>
        </strong>
      </div>
      <div class="sxGoalBar">
        <.meter value={min(@row.share || 0, 1)} max={1} tone={if (@row.share || 0) >= 1, do: "good", else: "accent"} />
        <span
          :if={@row.forecast && @row.goal && @row.goal > 0}
          class="sxGoalForecast"
          style={"left: #{fixed(min(@row.forecast / @row.goal, 1) * 100)}%"}
          title={dgettext("sales", "Forecast")}
          aria-hidden="true"
        ></span>
      </div>
      <span class="sxGoalMeta">
        {pct(@row.share, @locale)}
        <span :if={@row.forecast}>· {dgettext("sales", "Forecast about %{amount}",
          amount: money(@row.forecast, @locale, @currency)
        )}</span>
      </span>
    </div>
    """
  end

  defp pct(nil, _locale), do: "—"
  defp pct(share, locale), do: Format.pct(share, locale, 0)

  # ------------------------------------------------------------------------------------------------ top apps

  attr :top, :map, required: true
  attr :locale, :string, required: true

  @doc "The apps with the most earnings in the last 30 days."
  def top_apps(assigns) do
    ~H"""
    <section class="sxHomeBlock" id="home-top-apps" aria-labelledby="home-top-apps-title">
      <div class="sxHomeHead">
        <h2 id="home-top-apps-title">{title("top_apps")}</h2>
        <span class="muted">{range_label(@top.from, @top.to, @locale)}</span>
      </div>
      <p :if={@top.rows == []} class="muted">{dgettext("sales", "No earnings in this period.")}</p>
      <ol :if={@top.rows != []} class="sxBarRows">
        <li :for={row <- @top.rows} class="sxBarRow">
          <.link class="sxBarName" navigate={"/sales/apps/#{row.app_id}"} title={row.name}>{row.name}</.link>
          <span class="sxBarValue"><strong>{money(row.earnings, @locale, @top.currency)}</strong><small :if={row.share}>{Format.pct(
            row.share,
            @locale,
            0
          )}</small></span>
          <.meter value={row.share || 0} max={1} tone="accent" />
        </li>
      </ol>
    </section>
    """
  end

  defp fixed(number), do: :erlang.float_to_binary(number * 1.0, decimals: 2)
end
