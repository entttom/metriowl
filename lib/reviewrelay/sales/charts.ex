defmodule ReviewRelay.Sales.Charts do
  @moduledoc """
  The configurable chart block of `/sales` and of the personal overview (`docs/SALES_DASHBOARDS_CONCEPT.md`,
  section 7): one measure over time (or by weekday), split by app, store, country, product kind or product, with the
  top entries and "rest", an optional comparison line and optional layers (releases, average rating, 1-star spikes).

  `build/4` returns plain maps (no Ash structs, numbers as floats for drawing, `Decimal` totals for money) and never
  raises for odd settings: `spec/2` normalises every block setting (`ReviewRelay.Sales.DashboardLayout`).

  ## Measures (`metric`)

  | metric | meaning | money |
  |---|---|---|
  | `earnings` | `ReviewRelay.Sales.Earnings` (proceeds before refunds; Google Play settled or estimated) | yes |
  | `refunds` | refunded earnings (positive) | yes |
  | `downloads` | App Store first downloads + re-downloads | |
  | `installs` | Google Play daily user installs | |
  | `units_sold` | net units of paid apps, in-app purchases and subscriptions (both stores) | |
  | `active_subscriptions` | active App Store subscriptions on the last reported day of a period | |
  | `new_subscriptions` | new subscriptions (both stores) | |
  | `cancellations` | App Store subscription cancellations | |
  | `mrr` | monthly recurring revenue: App Store subscription proceeds spread over their subscription period, at the end of each period | yes |
  | `earnings_per_download` | earnings ÷ (downloads + installs) | yes |
  | `earnings_per_user` | earnings ÷ daily active installations (product analytics), summed over the days | yes |

  Money follows `filters.amounts`: per currency (one currency at a time, the largest first, `opts[:currency]` picks
  another one), converted into `opts[:target]`, or payouts (months only). Money measures exist only for financial
  actors; others get `metric: "downloads"`.
  """

  alias ReviewRelay.Actor
  alias ReviewRelay.ProductAnalytics.Signals
  alias ReviewRelay.Sales.{Access, ChartQuery, Earnings, Filters, FX, Query}

  @metrics ~w(earnings refunds units_sold downloads installs new_subscriptions active_subscriptions cancellations mrr
    earnings_per_download earnings_per_user)
  @money_metrics ~w(earnings refunds mrr earnings_per_download earnings_per_user)
  @ratio_metrics ~w(earnings_per_download earnings_per_user)
  @snapshot_metrics ~w(active_subscriptions mrr)
  @splits ~w(none app store country kind product)
  @displays ~w(bars lines area weekday)
  @granularities ~w(auto day week month)
  @compares ~w(none previous_period previous_year)
  @tops [3, 5, 10]
  @switches ~w(on off)

  @split_support %{
    "earnings" => @splits,
    "refunds" => @splits,
    "units_sold" => @splits,
    "downloads" => ~w(none app country),
    "installs" => ~w(none app country),
    "new_subscriptions" => ~w(none app store country product),
    "active_subscriptions" => ~w(none app country product),
    "cancellations" => ~w(none app country product),
    "mrr" => ~w(none app country product),
    "earnings_per_download" => ~w(none app),
    "earnings_per_user" => ~w(none app)
  }

  @converted_day_limit 400

  @doc "All measures in display order."
  def metrics, do: @metrics

  @doc "Measures that are money (financial actors only)."
  def money_metrics, do: @money_metrics

  @doc "Measures available to an actor (`financial?`)."
  def metrics_for(true), do: @metrics
  def metrics_for(false), do: @metrics -- @money_metrics

  @doc "Split dimensions in display order."
  def splits, do: @splits

  @doc "Split dimensions a measure supports (payouts: none, app, store, country)."
  def splits_for(metric, amounts \\ nil)
  def splits_for(metric, "payouts") when metric in ~w(earnings refunds), do: ~w(none app store country)
  def splits_for(metric, _amounts), do: Map.get(@split_support, metric, ["none"])

  @doc "Displays in display order."
  def displays, do: @displays

  @doc "Displays a measure supports (ratios and snapshots are lines, no weekday pattern)."
  def displays_for(metric) when metric in @ratio_metrics, do: ~w(lines)
  def displays_for(metric) when metric in @snapshot_metrics, do: ~w(bars lines area)
  def displays_for(_metric), do: @displays

  @doc "The block settings of a chart: `%{key => {allowed values, default}}` (see `ReviewRelay.Sales.DashboardLayout`)."
  def settings_spec do
    %{
      "metric" => {@metrics, "earnings"},
      "split" => {@splits, "app"},
      "display" => {@displays, "bars"},
      "granularity" => {@granularities, "auto"},
      "top" => {@tops, 5},
      "compare" => {@compares, "none"},
      "releases" => {@switches, "on"},
      "rating" => {@switches, "off"},
      "ones" => {@switches, "off"},
      "values" => {@switches, "on"},
      "period" => {[7, 30, 90, 365], 30}
    }
  end

  @doc """
  Normalised chart spec from block settings (missing or invalid values: defaults) for an actor's financial access and
  the money mode `amounts`.
  """
  @spec spec(map(), boolean(), String.t() | nil) :: map()
  def spec(settings, financial?, amounts \\ nil) do
    get = fn key ->
      {allowed, default} = Map.fetch!(settings_spec(), key)
      value = Map.get(settings || %{}, key)
      if value in allowed, do: value, else: default
    end

    metric = get.("metric")
    metric = if metric in metrics_for(financial?), do: metric, else: "downloads"
    split = get.("split")
    split = if split in splits_for(metric, money_mode(metric, amounts)), do: split, else: "none"
    display = get.("display")
    display = if display in displays_for(metric), do: display, else: hd(displays_for(metric))

    %{
      metric: metric,
      split: split,
      display: display,
      granularity: get.("granularity"),
      top: get.("top"),
      compare: if(display == "weekday", do: "none", else: get.("compare")),
      releases: get.("releases") == "on" and display != "weekday",
      rating: get.("rating") == "on" and display != "weekday",
      ones: get.("ones") == "on" and display != "weekday",
      values: get.("values") == "on" and display in ~w(bars weekday),
      period: get.("period")
    }
  end

  defp money_mode(metric, amounts) when metric in ~w(earnings refunds), do: amounts
  defp money_mode(_metric, "payouts"), do: nil
  defp money_mode(_metric, amounts), do: amounts

  # ------------------------------------------------------------------------------------------------ build

  @doc """
  The chart data. Options: `:target` (currency for converted amounts, default `"EUR"`), `:currency` (the currency
  shown per currency), `:hidden` (series keys hidden from the stack and the totals), `:today`.

  Result: `spec`, `metric`, `money?`, `amounts`, `currency` (unit of money values), `currencies` (per-currency mode:
  all currencies with money, largest first), `granularity`, `buckets`, `series` (`[%{key, type, label, color,
  values, total, hidden}]`, stacked in this order), `refunds` (earnings bars only: refunds per bucket), `totals`,
  `previous` (totals of the comparison period or `nil`), `previous_range`, `total`, `previous_total`, `leftover`
  (money without an exchange rate, per currency), `markers`, `rating`, `ones`.
  """
  @spec build(Actor.t(), Filters.t(), map(), keyword()) :: map()
  def build(actor, filters, settings, opts \\ []) do
    financial? = Access.financial?(actor)
    amounts = Map.get(filters, :amounts)
    spec = spec(settings, financial?, amounts)

    with %{} = ctx <- Query.ctx(actor, Keyword.take(opts, [:today])),
         %{} = q <- Query.params(ctx, filters) do
      Query.run(ctx, fn -> compute(actor, ctx, q, filters, spec, opts) end)
    else
      _ -> empty(spec, filters)
    end
  end

  defp compute(actor, ctx, q, filters, spec, opts) do
    amounts = if spec.metric in @money_metrics, do: Map.get(filters, :amounts), else: nil
    amounts = if amounts == "payouts" and spec.metric not in ~w(earnings refunds), do: nil, else: amounts
    g = granularity(spec, filters, amounts)
    weekday? = spec.display == "weekday"
    buckets = if weekday?, do: weekday_buckets(), else: Filters.buckets(filters.from, filters.to, g)
    unit = sql_unit(spec, filters, amounts, g)
    target = Keyword.get(opts, :target) || "EUR"

    env = %{
      actor: actor,
      ctx: ctx,
      q: q,
      spec: spec,
      amounts: amounts,
      unit: unit,
      g: g,
      target: target,
      fx: if(amounts == "converted", do: FX.table(Date.add(filters.from, -400), filters.to))
    }

    {points, leftover} = points(env, filters.from, filters.to)
    {points, currency, currencies} = pick_currency(points, spec.metric, amounts, target, opts[:currency], filters)

    labels = labels(ctx, points, spec.split)
    hidden = MapSet.new(List.wrap(opts[:hidden]))

    per_key = aggregate(points, buckets, spec, g, filters, weekday?, env, currency)
    series = top_series(per_key, spec, labels, length(buckets), hidden)
    totals = totals(series, length(buckets), spec.metric)

    {previous, previous_range} =
      if spec.compare != "none" and not weekday? do
        previous_totals(env, filters, spec, g, currency, opts)
      else
        {nil, nil}
      end

    refunds =
      if spec.metric == "earnings" and spec.display == "bars" and not weekday? do
        points
        |> Enum.reject(&(MapSet.member?(hidden, &1.key) and spec.split != "none"))
        |> Enum.map(&%{&1 | value: &1.refunds})
        |> bucket_sums(buckets, g)
        |> Enum.map(&if(is_number(&1) and &1 == 0, do: nil, else: &1))
      end

    layers = if weekday?, do: %{markers: [], rating: nil, ones: []}, else: layers(ctx, q, filters, spec, buckets, g)

    %{
      spec: spec,
      metric: spec.metric,
      money?: spec.metric in @money_metrics,
      amounts: amounts,
      currency: currency,
      currencies: currencies,
      target: target,
      granularity: if(weekday?, do: :weekday, else: g),
      buckets: buckets,
      series: series,
      refunds: refunds,
      totals: totals,
      previous: previous,
      previous_range: previous_range,
      total: grand_total(series, totals, spec.metric, per_key),
      previous_total: previous && sum_values(previous),
      leftover: leftover |> Enum.group_by(& &1.currency) |> Map.new(fn {c, l} -> {c, sum_dec(l, :value)} end),
      markers: layers.markers,
      rating: layers.rating,
      ones: layers.ones
    }
  end

  defp empty(spec, filters) do
    %{
      spec: spec,
      metric: spec.metric,
      money?: spec.metric in @money_metrics,
      amounts: Map.get(filters, :amounts),
      currency: nil,
      currencies: [],
      target: nil,
      granularity: filters.granularity,
      buckets: [],
      series: [],
      refunds: nil,
      totals: [],
      previous: nil,
      previous_range: nil,
      total: nil,
      previous_total: nil,
      leftover: %{},
      markers: [],
      rating: nil,
      ones: []
    }
  end

  defp granularity(_spec, filters, "payouts"), do: if(filters.granularity == :year, do: :year, else: :month)
  defp granularity(%{granularity: "auto"}, filters, _amounts), do: filters.granularity
  defp granularity(%{granularity: g}, _filters, _amounts), do: String.to_existing_atom(g)

  defp sql_unit(%{display: "weekday"}, _filters, _amounts, _g), do: :day
  defp sql_unit(%{metric: m}, _filters, _amounts, _g) when m in @snapshot_metrics, do: :day

  defp sql_unit(_spec, filters, "converted", g) do
    if Date.diff(filters.to, filters.from) < @converted_day_limit, do: :day, else: g
  end

  defp sql_unit(_spec, _filters, _amounts, g), do: g

  defp weekday_buckets, do: Enum.map(1..7, &%{weekday: &1})

  # ------------------------------------------------------------------------------------------------ points

  # A point: %{date, key, value, refunds (money only), currency (money only), title}.
  defp points(env, from, to) do
    case env.spec.metric do
      metric when metric in ~w(earnings refunds) -> money_points(env, from, to, metric)
      "mrr" -> mrr_points(env, from, to)
      metric when metric in @ratio_metrics -> {ratio_points(env, from, to), []}
      metric -> {count_points(env, from, to, metric), []}
    end
  end

  defp money_points(env, from, to, metric) do
    dim = env.spec.split

    rows =
      if env.amounts == "payouts",
        do: Earnings.payouts(env.ctx, env.q, from, to, dim),
        else: Earnings.rows(env.ctx, env.q, from, to, env.unit, dim)

    {rows, leftover} = maybe_convert(rows, env)
    field = if metric == "refunds", do: :refunds, else: :earnings

    points =
      Enum.map(rows, fn row ->
        %{
          date: row.date,
          key: key(row, dim),
          title: row.title,
          value: Map.fetch!(row, field),
          refunds: row.refunds,
          currency: row.currency
        }
      end)

    {points, Enum.map(leftover, &%{currency: &1.currency, value: Map.fetch!(&1, field)})}
  end

  defp maybe_convert(rows, %{amounts: "converted", target: target, fx: fx}), do: Earnings.convert(rows, target, fx)
  defp maybe_convert(rows, _env), do: {rows, []}

  defp count_points(env, from, to, metric) do
    %{ctx: ctx, q: q, unit: unit, spec: %{split: split}} = env
    unit_text = Atom.to_string(unit)
    sql_dim = if split in ~w(country kind product), do: split, else: "none"

    rows =
      case metric do
        "downloads" ->
          ctx
          |> ChartQuery.counts(q, from, to, unit_text, sql_dim)
          |> Enum.filter(&(&1.store == "apple" and &1.kind in ~w(download redownload)))
          |> Enum.map(&Map.put(&1, :units, &1.gross))

        "units_sold" ->
          ctx
          |> ChartQuery.counts(q, from, to, unit_text, sql_dim)
          |> Enum.filter(&sold?/1)

        "installs" ->
          ctx |> ChartQuery.installs(q, from, to, unit_text, sql_dim) |> Enum.map(&Map.put(&1, :store, "google_play"))

        "new_subscriptions" ->
          ChartQuery.new_subscriptions(ctx, q, from, to, unit_text, sql_dim)

        "cancellations" ->
          ctx |> ChartQuery.cancellations(q, from, to, unit_text, sql_dim) |> Enum.map(&Map.put(&1, :store, "apple"))

        "active_subscriptions" ->
          ctx |> ChartQuery.active_subscriptions(q, from, to, sql_dim) |> Enum.map(&Map.put(&1, :store, "apple"))
      end

    Enum.map(rows, fn row ->
      row = if split == "kind", do: %{row | dim: Earnings.kind_group(row.dim)}, else: row
      %{date: row.date, key: key(row, split), title: Map.get(row, :title) || "", value: row.units, currency: nil}
    end)
  end

  defp sold?(%{kind: kind}) when kind in ~w(iap subscription), do: true
  defp sold?(%{kind: "download", paid: true}), do: true
  defp sold?(_row), do: false

  # Earnings and the denominator of a ratio as separate point lists, tagged; divided per bucket in `aggregate/8`.
  defp ratio_points(env, from, to) do
    {money, _leftover} = money_points(%{env | spec: %{env.spec | metric: "earnings"}}, from, to, "earnings")
    money = Enum.map(money, &Map.put(&1, :part, :num))

    den =
      case env.spec.metric do
        "earnings_per_download" ->
          count_points(env, from, to, "downloads") ++ count_points(env, from, to, "installs")

        "earnings_per_user" ->
          apps = env.q.apps

          env.actor
          |> Signals.daily_active(apps, from, to)
          |> Enum.map(fn {{app_id, date}, n} ->
            %{
              date: Filters.bucket_start(date, env.unit),
              key: if(env.spec.split == "app", do: app_id, else: "total"),
              title: "",
              value: n,
              currency: nil
            }
          end)
      end

    money ++ Enum.map(den, &Map.put(&1, :part, :den))
  end

  # MRR at the end of every period: subscription proceeds of the sales within the subscription period before it,
  # divided by the months of that period.
  defp mrr_points(env, from, to) do
    dim = env.spec.split
    sql_dim = if dim in ~w(country product), do: dim, else: "none"

    rows =
      env.ctx
      |> ChartQuery.subscription_proceeds(env.q, Date.add(from, -366), to, sql_dim)
      |> Enum.map(&Map.merge(&1, %{store: "apple", refunds: Decimal.new(0)}))

    {rows, leftover} = maybe_convert(rows, env)

    points =
      Enum.map(rows, fn row ->
        {days, months} = period_length(row.period)

        %{
          date: row.date,
          key: key(row, dim),
          title: row.title,
          value: row.earnings,
          currency: row.currency,
          refunds: Decimal.new(0),
          days: days,
          monthly: Decimal.div(row.earnings, Decimal.from_float(months))
        }
      end)

    {points, Enum.map(leftover, &%{currency: &1.currency, value: &1.earnings})}
  end

  @doc """
  Length of an App Store subscription period (`"1 Month"`, `"3 Months"`, `"1 Year"`, `"7 Days"`, `"1 Week"`) as
  `{days, months}`; unknown periods count as one month.

      iex> ReviewRelay.Sales.Charts.period_length("1 Year")
      {365, 11.992}
      iex> ReviewRelay.Sales.Charts.period_length("")
      {30, 1.0}
  """
  def period_length(period) when is_binary(period) do
    case Regex.run(~r/^\s*(\d+)\s*(day|week|month|year)s?\s*$/i, period) do
      [_, n, unit] ->
        n = String.to_integer(n)

        days =
          case String.downcase(unit) do
            "day" -> n
            "week" -> 7 * n
            "month" -> 30 * n
            "year" -> 365 * n
          end

        months = if String.downcase(unit) == "month", do: n * 1.0, else: Float.round(days / 30.4375, 3)
        {max(days, 1), max(months, 0.001)}

      _ ->
        {30, 1.0}
    end
  end

  def period_length(_), do: {30, 1.0}

  defp key(_row, "none"), do: "total"
  defp key(row, "app"), do: row.app_id || ""
  defp key(row, "store"), do: row.store
  defp key(%{dim: dim}, _split) when dim in [nil, ""], do: "unknown"
  defp key(row, _split), do: row.dim

  # ------------------------------------------------------------------------------------------------ currency

  defp pick_currency(points, metric, amounts, target, requested, filters) when metric in @money_metrics do
    case amounts do
      "converted" ->
        {Enum.filter(points, &(Map.get(&1, :currency) in [nil, target])), target, [target]}

      _ ->
        money = Enum.filter(points, &is_binary(Map.get(&1, :currency)))

        currencies =
          money
          |> Enum.group_by(& &1.currency)
          |> Enum.map(fn {c, list} -> {c, list |> Enum.map(&abs(Decimal.to_float(&1.value))) |> Enum.sum()} end)
          |> Enum.sort_by(fn {c, total} -> {-total, c} end)
          |> Enum.map(&elem(&1, 0))

        currency =
          cond do
            requested in currencies -> requested
            filters.currency in currencies -> filters.currency
            true -> List.first(currencies)
          end

        {Enum.filter(points, &(Map.get(&1, :currency) in [nil, currency])), currency, currencies}
    end
  end

  defp pick_currency(points, _metric, _amounts, _target, _requested, _filters), do: {points, nil, []}

  # ------------------------------------------------------------------------------------------------ aggregation

  # %{key => [value per bucket]} with numbers (floats for money, integers for counts) or nil (no data).
  defp aggregate(points, buckets, spec, g, filters, weekday?, _env, _currency) do
    n = length(buckets)

    cond do
      spec.metric in @ratio_metrics ->
        {num, den} = Enum.split_with(points, &(&1.part == :num))
        nums = per_key(num, buckets, g, weekday?, filters)
        dens = per_key(den, buckets, g, weekday?, filters)

        Map.new(nums, fn {key, values} ->
          ds = Map.get(dens, key, List.duplicate(nil, n))
          {key, Enum.zip_with(values, ds, &ratio/2)}
        end)

      spec.metric == "mrr" ->
        mrr(points, buckets)

      spec.metric == "active_subscriptions" ->
        snapshot(points, buckets, g)

      true ->
        per_key(points, buckets, g, weekday?, filters)
    end
  end

  defp per_key(points, buckets, g, weekday?, filters) do
    n = length(buckets)
    index = if weekday?, do: %{}, else: bucket_index(buckets, g)
    weekday_counts = if weekday?, do: weekday_counts(filters.from, filters.to)

    points
    |> Enum.group_by(& &1.key)
    |> Map.new(fn {key, list} ->
      sums =
        Enum.reduce(list, %{}, fn p, acc ->
          i = if weekday?, do: Date.day_of_week(p.date) - 1, else: Map.get(index, Filters.bucket_start(p.date, g))
          if i, do: Map.update(acc, i, number(p.value), &(&1 + number(p.value))), else: acc
        end)

      values =
        for i <- 0..(n - 1)//1 do
          value = Map.get(sums, i)

          cond do
            is_nil(value) -> nil
            weekday? -> value / max(Map.get(weekday_counts, i + 1, 1), 1)
            true -> value
          end
        end

      {key, values}
    end)
  end

  defp bucket_sums(points, buckets, g) do
    index = bucket_index(buckets, g)

    sums =
      Enum.reduce(points, %{}, fn p, acc ->
        case Map.get(index, Filters.bucket_start(p.date, g)) do
          nil -> acc
          i -> Map.update(acc, i, number(p.value), &(&1 + number(p.value)))
        end
      end)

    for i <- 0..(length(buckets) - 1)//1, do: Map.get(sums, i)
  end

  defp bucket_index(buckets, g) do
    buckets
    |> Enum.with_index()
    |> Map.new(fn {b, i} -> {Filters.bucket_start(b.date, g), i} end)
  end

  defp weekday_counts(from, to) do
    from |> Date.range(to) |> Enum.frequencies_by(&Date.day_of_week/1)
  end

  # The value of a state measure is the one of the last day with data in the period (per key).
  defp snapshot(points, buckets, _g) do
    points
    |> Enum.group_by(& &1.key)
    |> Map.new(fn {key, list} ->
      by_day =
        list
        |> Enum.group_by(& &1.date)
        |> Map.new(fn {d, l} -> {d, l |> Enum.map(&number(&1.value)) |> Enum.sum()} end)

      values =
        Enum.map(buckets, fn b ->
          by_day
          |> Enum.filter(fn {d, _} -> in_bucket?(d, b) end)
          |> Enum.max_by(fn {d, _} -> Date.to_gregorian_days(d) end, fn -> nil end)
          |> case do
            nil -> nil
            {_d, v} -> v
          end
        end)

      {key, values}
    end)
  end

  defp mrr(points, buckets) do
    points
    |> Enum.group_by(& &1.key)
    |> Map.new(fn {key, list} ->
      values =
        Enum.map(buckets, fn b ->
          active =
            Enum.filter(
              list,
              &(Date.compare(&1.date, b.period_end) != :gt and Date.diff(b.period_end, &1.date) < &1.days)
            )

          case active do
            [] -> nil
            list -> list |> Enum.map(&Decimal.to_float(&1.monthly)) |> Enum.sum()
          end
        end)

      {key, values}
    end)
  end

  defp in_bucket?(date, b), do: Date.compare(date, b.date) != :lt and Date.compare(date, b.period_end) != :gt

  defp ratio(nil, _den), do: nil
  defp ratio(_num, nil), do: nil
  defp ratio(_num, den) when den <= 0, do: nil
  defp ratio(num, den), do: num / den

  defp number(%Decimal{} = d), do: Decimal.to_float(d)
  defp number(n) when is_integer(n), do: n
  defp number(n) when is_float(n), do: n
  defp number(_), do: 0

  # ------------------------------------------------------------------------------------------------ series

  defp top_series(per_key, spec, labels, n, hidden) do
    ranked =
      per_key
      |> Enum.map(fn {key, values} -> {key, values, sum_values(values) || 0} end)
      |> Enum.sort_by(fn {key, _values, total} -> {-abs(total), Map.get(labels, key, %{label: key}).label || key} end)

    {top, rest} =
      if spec.split == "none" or (spec.metric in @ratio_metrics and length(ranked) <= spec.top),
        do: {ranked, []},
        else: Enum.split(ranked, spec.top)

    top_series =
      top
      |> Enum.with_index()
      |> Enum.map(fn {{key, values, total}, i} ->
        info = Map.get(labels, key, %{type: spec.split, label: nil})

        %{
          key: key,
          type: info.type,
          label: info.label,
          color: rem(i, 7) + 1,
          values: values,
          total: total,
          hidden: MapSet.member?(hidden, key)
        }
      end)

    rest_series =
      case rest do
        [] ->
          []

        list when spec.metric in @ratio_metrics ->
          # A ratio of the rest cannot be added up from ratios; the rest is left out of ratio charts.
          _ = list
          []

        list ->
          values =
            Enum.reduce(list, List.duplicate(nil, n), fn {_key, vals, _total}, acc ->
              Enum.zip_with(acc, vals, &add/2)
            end)

          [
            %{
              key: "rest",
              type: :rest,
              label: nil,
              color: 0,
              values: values,
              total: sum_values(values) || 0,
              hidden: MapSet.member?(hidden, "rest"),
              count: length(list)
            }
          ]
      end

    top_series ++ rest_series
  end

  defp add(nil, b), do: b
  defp add(a, nil), do: a
  defp add(a, b), do: a + b

  defp totals(series, n, metric) when metric in @ratio_metrics do
    # The total of a ratio is not the sum of the ratios of its parts; without a split there is one series.
    case series do
      [single] -> single.values
      _ -> List.duplicate(nil, n)
    end
  end

  defp totals(series, n, _metric) do
    series
    |> Enum.reject(& &1.hidden)
    |> Enum.reduce(List.duplicate(nil, n), fn s, acc -> Enum.zip_with(acc, s.values, &add/2) end)
  end

  defp grand_total(_series, _totals, metric, _per_key) when metric in @snapshot_metrics, do: nil

  defp grand_total(series, _totals, metric, _per_key) when metric in @ratio_metrics do
    case series do
      [single] -> average(single.values)
      _ -> nil
    end
  end

  defp grand_total(_series, totals, _metric, _per_key), do: sum_values(totals)

  defp average(values) do
    case Enum.filter(values, &is_number/1) do
      [] -> nil
      list -> Enum.sum(list) / length(list)
    end
  end

  defp sum_values(values) do
    case Enum.filter(values, &is_number/1) do
      [] -> nil
      list -> Enum.sum(list)
    end
  end

  defp sum_dec(list, key), do: Enum.reduce(list, Decimal.new(0), &Decimal.add(&2, Map.fetch!(&1, key)))

  defp previous_totals(env, filters, spec, g, currency, _opts) do
    compare = String.to_existing_atom(spec.compare)

    case Filters.compare_range(%{filters | compare: compare}) do
      nil ->
        {nil, nil}

      {pf, pt} ->
        buckets = Filters.buckets(pf, pt, g)
        {points, _leftover} = points(env, pf, pt)

        points =
          if currency && spec.metric in @money_metrics,
            do: Enum.filter(points, &(Map.get(&1, :currency) in [nil, currency])),
            else: points

        per_key = aggregate(points, buckets, spec, g, %{filters | from: pf, to: pt}, false, env, currency)

        values =
          if spec.metric in @ratio_metrics do
            case Map.values(per_key) do
              [single] -> single
              _ -> nil
            end
          else
            Enum.reduce(
              Map.values(per_key),
              List.duplicate(nil, length(buckets)),
              &Enum.zip_with(&2, &1, fn a, b -> add(a, b) end)
            )
          end

        {values, {pf, pt}}
    end
  end

  # ------------------------------------------------------------------------------------------------ labels

  defp labels(ctx, points, "app") do
    names = ctx |> Query.apps(nil) |> Map.new(&{&1.id, &1.name})

    points
    |> Enum.map(& &1.key)
    |> Enum.uniq()
    |> Map.new(&{&1, %{type: :app, label: Map.get(names, &1)}})
  end

  # Products are named by their title; two products with the same title (an app in both stores) show their key.
  defp labels(_ctx, points, "product") do
    titles =
      points
      |> Enum.group_by(& &1.key)
      |> Map.new(fn {key, list} ->
        {key, Enum.find_value(list, &if(&1.title not in [nil, ""], do: &1.title)) || key}
      end)

    counts = titles |> Map.values() |> Enum.frequencies()

    Map.new(titles, fn {key, title} ->
      {key,
       %{
         type: :product,
         label: if(Map.get(counts, title, 0) > 1 and title != key, do: "#{title} (#{key})", else: title)
       }}
    end)
  end

  defp labels(_ctx, points, split) do
    type = if split == "none", do: :total, else: String.to_existing_atom(split)
    points |> Enum.map(& &1.key) |> Enum.uniq() |> Map.new(&{&1, %{type: type, label: nil}})
  end

  # ------------------------------------------------------------------------------------------------ layers

  defp layers(ctx, q, filters, spec, buckets, g) do
    index = bucket_index(buckets, g)
    at = fn date -> Map.get(index, Filters.bucket_start(date, g)) end

    markers =
      if spec.releases do
        ctx
        |> Query.releases(q.apps, filters.from, filters.to)
        |> Enum.flat_map(fn r ->
          case at.(Filters.pacific_date(r.released_at)) do
            nil -> []
            i -> [%{index: i, label: "#{r.app_name} #{r.version}"}]
          end
        end)
        |> Enum.uniq()
      else
        []
      end

    reviews =
      if spec.rating or spec.ones,
        do: ChartQuery.review_days(ctx, q.apps, Date.add(filters.from, -30), filters.to),
        else: []

    rating =
      if spec.rating do
        sums =
          reviews
          |> Enum.filter(&(Date.compare(&1.date, filters.from) != :lt))
          |> Enum.reduce(%{}, fn r, acc ->
            case at.(r.date) do
              nil -> acc
              i -> Map.update(acc, i, {r.n, r.sum}, fn {n, s} -> {n + r.n, s + r.sum} end)
            end
          end)

        for i <- 0..(length(buckets) - 1)//1 do
          case Map.get(sums, i) do
            {n, s} when n > 0 -> Float.round(s / n, 2)
            _ -> nil
          end
        end
      end

    ones = if spec.ones, do: one_star_spikes(reviews, filters, at), else: []

    %{markers: markers, rating: rating, ones: ones}
  end

  @doc false
  # Days with at least 3 one-star reviews and at least twice the daily average of the 30 days before.
  def one_star_spikes(reviews, filters, at) do
    by_day =
      reviews
      |> Enum.group_by(& &1.date)
      |> Map.new(fn {d, list} -> {d, list |> Enum.map(& &1.ones) |> Enum.sum()} end)

    filters.from
    |> Date.range(filters.to)
    |> Enum.flat_map(fn day ->
      count = Map.get(by_day, day, 0)
      before = for k <- 1..30, do: Map.get(by_day, Date.add(day, -k), 0)
      avg = Enum.sum(before) / 30

      if count >= 3 and count >= 2 * avg, do: [%{index: at.(day), date: day, count: count}], else: []
    end)
    |> Enum.reject(&is_nil(&1.index))
    |> Enum.group_by(& &1.index)
    |> Enum.map(fn {i, list} -> %{index: i, count: list |> Enum.map(& &1.count) |> Enum.sum()} end)
    |> Enum.sort_by(& &1.index)
  end

  # ------------------------------------------------------------------------------------------------ detail

  @doc """
  The figures of one period of a chart (a click on a bar): the measure by app, by country and by product (where the
  measure supports the split, the top 5 each) and the reviews of that period. `bucket` is `%{date, period_end}`.
  """
  @spec detail(Actor.t(), Filters.t(), map(), map(), keyword()) :: map()
  def detail(actor, filters, settings, %{date: from, period_end: to}, opts \\ []) do
    financial? = Access.financial?(actor)
    spec = spec(settings, financial?, Map.get(filters, :amounts))
    range = %{filters | from: from, to: to, granularity: :day, compare: :none}

    splits =
      Enum.filter(~w(app country product), &(&1 in splits_for(spec.metric, Map.get(filters, :amounts))))

    parts =
      Map.new(splits, fn split ->
        chart =
          build(
            actor,
            range,
            Map.merge(settings || %{}, %{
              "split" => split,
              "display" => "lines",
              "top" => 5,
              "compare" => "none",
              "granularity" => "auto"
            }),
            Keyword.put(opts, :hidden, [])
          )

        rows =
          chart.series
          |> Enum.map(&%{key: &1.key, type: &1.type, label: &1.label, value: series_value(&1, spec.metric)})
          |> Enum.reject(&is_nil(&1.value))

        {split, %{rows: rows, currency: chart.currency}}
      end)

    reviews =
      with %{} = ctx <- Query.ctx(actor, Keyword.take(opts, [:today])),
           %{} = q <- Query.params(ctx, filters) do
        Query.run(ctx, fn ->
          days = ChartQuery.review_days(ctx, q.apps, from, to)
          n = days |> Enum.map(& &1.n) |> Enum.sum()

          %{
            count: n,
            average: if(n > 0, do: Float.round((days |> Enum.map(& &1.sum) |> Enum.sum()) / n, 2)),
            ones: days |> Enum.map(& &1.ones) |> Enum.sum(),
            latest: ChartQuery.reviews_of(ctx, q.apps, from, to, 5)
          }
        end)
      else
        _ -> %{count: 0, average: nil, ones: 0, latest: []}
      end

    %{from: from, to: to, metric: spec.metric, parts: parts, reviews: reviews}
  end

  defp series_value(series, metric) when metric in @snapshot_metrics,
    do: series.values |> Enum.filter(&is_number/1) |> List.last()

  defp series_value(series, metric) when metric in @ratio_metrics, do: average(series.values)
  defp series_value(series, _metric), do: sum_values(series.values)
end
