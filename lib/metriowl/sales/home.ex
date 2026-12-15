defmodule MetriOwl.Sales.Home do
  @moduledoc """
  Interface of the sales area for the personal overview `/` (`docs/SALES_DASHBOARDS_CONCEPT.md`, section 6):
  the earnings tiles, the top apps by earnings and the monthly goal with its forecast. Financial actors only
  (`nil` otherwise); the callers hide the blocks.

  * **"Yesterday"** is the last complete day: the oldest `sales_synced_through` of the enabled sales sources (every
    store has delivered it), at most yesterday (Pacific time). There is no "today" (the stores report with a delay). The tile only says
    "yesterday" when this day is the viewer's yesterday, otherwise "last report day".
  * Money follows the view's `amounts` (`nil` per currency, `"converted"`, `"payouts"`, see
    `MetriOwl.Sales.Filters`). Per currency the values are `Money.t()` maps; converted they are amounts in the
    target currency (plus `leftover` per currency without a rate). In the payouts mode the tiles are the last month
    with payouts, the month before and the year so far.
  """

  alias MetriOwl.Actor
  alias MetriOwl.Sales.{Access, Earnings, Filters, FX, Goals, Money, Preferences, Query}

  @doc """
  The last complete report day for the actor's tenant (see moduledoc); yesterday PT without sources.
  """
  @spec last_day(Actor.t(), keyword()) :: Date.t()
  def last_day(actor, opts \\ []) do
    yesterday = Filters.latest_report_day(Keyword.get_lazy(opts, :today, &Filters.pacific_today/0))

    case Query.ctx(actor, Keyword.take(opts, [:today])) do
      %{} = ctx ->
        synced =
          ctx
          |> Query.run(fn -> Query.sources(ctx) end)
          |> Enum.filter(&(&1.enabled and &1.sales_enabled and not is_nil(&1.sales_synced_through)))
          |> Enum.map(& &1.sales_synced_through)

        case synced do
          [] -> yesterday
          days -> days |> Enum.min(Date) |> then(&Enum.min([&1, yesterday], Date))
        end

      _ ->
        yesterday
    end
  end

  @doc """
  Earnings tiles: `%{last_day, amounts, currency, tiles: [%{key, from, to, earnings, refunds, previous, change}],
  spark: [%{date, value}], leftover}` or `nil` (not financial / no tenant). `key` is `"day"`, `"week"`, `"month"`
  (payouts: `"payout_month"`, `"payout_previous"`, `"payout_year"`).
  """
  @spec summary(Actor.t(), keyword()) :: map() | nil
  def summary(actor, opts \\ []) do
    if Access.financial?(actor) do
      amounts = Keyword.get(opts, :amounts)
      target = Keyword.get_lazy(opts, :target, fn -> Preferences.target_currency(actor) end)
      last = Keyword.get_lazy(opts, :last_day, fn -> last_day(actor, opts) end)

      with %{} = ctx <- Query.ctx(actor, Keyword.take(opts, [:today])),
           %{} = q <- Query.params(ctx, %{app_ids: nil}) do
        Query.run(ctx, fn -> build_summary(ctx, q, amounts, target, last) end)
      end
    end
  end

  defp build_summary(ctx, q, "payouts", target, last) do
    from = Date.new!(last.year - 1, 1, 1)
    rows = Earnings.payouts(ctx, q, from, last, "none")
    months = rows |> Enum.map(& &1.date) |> Enum.uniq() |> Enum.sort(Date)
    latest = List.last(months)
    previous = latest && Enum.at(months, -2)
    year_from = if latest, do: Date.new!(latest.year, 1, 1), else: Date.new!(last.year, 1, 1)
    sum = fn pred -> money_of(Enum.filter(rows, pred)) end

    tile = fn key, tile_from, tile_to, pred, prev_pred ->
      current = sum.(pred)
      prev = prev_pred && sum.(prev_pred)

      %{
        key: key,
        from: tile_from,
        to: tile_to,
        earnings: current.earnings,
        refunds: current.refunds,
        previous: prev && prev.earnings
      }
    end

    tiles =
      if latest do
        [
          tile.(
            "payout_month",
            latest,
            Date.end_of_month(latest),
            &(&1.date == latest),
            previous && (&(&1.date == previous))
          ),
          if(previous,
            do: tile.("payout_previous", previous, Date.end_of_month(previous), &(&1.date == previous), nil)
          ),
          tile.("payout_year", year_from, Date.end_of_month(latest), &(Date.compare(&1.date, year_from) != :lt), nil)
        ]
        |> Enum.reject(&is_nil/1)
      else
        []
      end

    %{
      last_day: last,
      amounts: "payouts",
      currency: dominant(rows),
      target: target,
      tiles: tiles,
      spark: [],
      leftover: %{}
    }
  end

  defp build_summary(ctx, q, amounts, target, last) do
    from = Date.add(Date.beginning_of_month(Date.add(last, -31)), 0)
    spark_from = Date.add(last, -29)
    day_rows = Earnings.rows(ctx, q, Enum.min([from, Date.add(spark_from, -7)], Date), last, :day, "none")

    {rows, leftover} =
      if amounts == "converted",
        do: Earnings.convert(day_rows, target, FX.table(Date.add(from, -10), last)),
        else: {day_rows, []}

    in_range = fn a, b -> Enum.filter(rows, &(Date.compare(&1.date, a) != :lt and Date.compare(&1.date, b) != :gt)) end
    month_from = Date.beginning_of_month(last)
    prev_month_from = Date.beginning_of_month(Date.add(month_from, -1))
    prev_month_to = Enum.min([Date.add(prev_month_from, last.day - 1), Date.end_of_month(prev_month_from)], Date)

    periods = [
      {"day", last, last, Date.add(last, -7), Date.add(last, -7)},
      {"week", Date.add(last, -6), last, Date.add(last, -13), Date.add(last, -7)},
      {"month", month_from, last, prev_month_from, prev_month_to}
    ]

    tiles =
      Enum.map(periods, fn {key, a, b, pa, pb} ->
        current = money_of(in_range.(a, b))
        prev = money_of(in_range.(pa, pb))

        %{
          key: key,
          from: a,
          to: b,
          earnings: current.earnings,
          refunds: current.refunds,
          previous: prev.earnings,
          previous_range: {pa, pb}
        }
      end)

    currency = if amounts == "converted", do: target, else: dominant(rows)

    spark =
      Enum.map(Date.range(spark_from, last), fn day ->
        value =
          rows
          |> Enum.filter(&(&1.date == day and &1.currency == currency))
          |> Enum.reduce(Decimal.new(0), &Decimal.add(&2, &1.earnings))

        %{date: day, value: Decimal.to_float(value)}
      end)

    %{
      last_day: last,
      amounts: amounts,
      currency: currency,
      target: target,
      tiles: tiles,
      spark: spark,
      leftover: leftover |> money_of() |> Map.get(:earnings)
    }
  end

  # %{earnings: Money.t(), refunds: Money.t()} of rows (per currency; converted rows all have the target currency).
  defp money_of(rows) do
    %{
      earnings: Money.sum_by_currency(rows, & &1.currency, & &1.earnings),
      refunds: rows |> Enum.reject(&Decimal.eq?(&1.refunds, 0)) |> Money.sum_by_currency(& &1.currency, & &1.refunds)
    }
  end

  defp dominant(rows) do
    rows
    |> Enum.group_by(& &1.currency)
    |> Enum.max_by(fn {_c, list} -> list |> Enum.map(&abs(Decimal.to_float(&1.earnings))) |> Enum.sum() end, fn ->
      {nil, []}
    end)
    |> elem(0)
  end

  @doc """
  The apps with the most earnings in the 30 days up to the last complete day: `%{currency, from, to, rows: [%{app_id,
  name, earnings, share}]}` (at most `limit`, default 5). Per currency the dominant currency is ranked; converted
  amounts rank everything in the target currency. `nil` for non-financial actors.
  """
  @spec top_apps(Actor.t(), keyword()) :: map() | nil
  def top_apps(actor, opts \\ []) do
    if Access.financial?(actor) do
      limit = Keyword.get(opts, :limit, 5)
      amounts = Keyword.get(opts, :amounts)
      target = Keyword.get_lazy(opts, :target, fn -> Preferences.target_currency(actor) end)
      last = Keyword.get_lazy(opts, :last_day, fn -> last_day(actor, opts) end)
      from = if amounts == "payouts", do: Date.beginning_of_month(Date.add(last, -62)), else: Date.add(last, -29)

      with %{} = ctx <- Query.ctx(actor, Keyword.take(opts, [:today])),
           %{} = q <- Query.params(ctx, %{app_ids: nil}) do
        Query.run(ctx, fn ->
          raw =
            if amounts == "payouts",
              do: Earnings.payouts(ctx, q, from, last, "none"),
              else: Earnings.rows(ctx, q, from, last, :day, "none")

          {rows, _left} =
            if amounts == "converted",
              do: Earnings.convert(raw, target, FX.table(Date.add(from, -10), last)),
              else: {raw, []}

          currency = if amounts == "converted", do: target, else: dominant(rows)
          names = ctx |> Query.apps(nil) |> Map.new(&{&1.id, &1.name})

          per_app =
            rows
            |> Enum.filter(&(&1.currency == currency and &1.app_id not in [nil, ""]))
            |> Enum.group_by(& &1.app_id)
            |> Enum.map(fn {app_id, list} ->
              {app_id, Enum.reduce(list, Decimal.new(0), &Decimal.add(&2, &1.earnings))}
            end)
            |> Enum.filter(fn {_id, amount} -> Decimal.gt?(amount, 0) end)
            |> Enum.sort_by(fn {_id, amount} -> Decimal.to_float(amount) end, :desc)

          total = Enum.reduce(per_app, Decimal.new(0), fn {_id, a}, acc -> Decimal.add(acc, a) end)

          %{
            currency: currency,
            from: from,
            to: last,
            rows:
              per_app
              |> Enum.take(limit)
              |> Enum.map(fn {app_id, amount} ->
                %{
                  app_id: app_id,
                  name: Map.get(names, app_id, app_id),
                  earnings: amount,
                  share: if(Decimal.gt?(total, 0), do: Decimal.to_float(Decimal.div(amount, total)))
                }
              end)
          }
        end)
      end
    end
  end

  @doc """
  The goal of the month of the last complete day with progress and forecast:
  `%{month, last_day, currency, total: progress | nil, apps: [progress]}`, a progress being
  `%{app_id, name, goal, achieved, forecast, share}` (amounts as floats in the goal currency). `nil` for
  non-financial actors; `total: nil, apps: []` when no goal is set. `opts[:currency]` converts goal and earnings into
  that currency (default: the currency of the goal).
  """
  @spec goal_progress(Actor.t(), keyword()) :: map() | nil
  def goal_progress(actor, opts \\ []) do
    if Access.financial?(actor) do
      last = Keyword.get_lazy(opts, :last_day, fn -> last_day(actor, opts) end)
      month = last |> Date.to_iso8601() |> binary_part(0, 7)
      goals = Goals.for_month(actor, month)

      if is_nil(goals.total) and goals.apps == %{} do
        %{month: month, last_day: last, currency: nil, total: nil, apps: []}
      else
        compute_progress(actor, goals, month, last, opts)
      end
    end
  end

  defp compute_progress(actor, goals, month, last, opts) do
    currency =
      opts[:currency] || (goals.total && goals.total.currency) ||
        goals.apps |> Map.values() |> hd() |> Map.get(:currency)

    window_from = Date.add(last, -(Goals.window_days() - 1))
    month_from = Date.beginning_of_month(last)
    from = Enum.min([window_from, month_from], Date)

    with %{} = ctx <- Query.ctx(actor, Keyword.take(opts, [:today])),
         %{} = q <- Query.params(ctx, %{app_ids: nil}) do
      Query.run(ctx, fn ->
        raw = Earnings.rows(ctx, q, from, last, :day, "none")
        {rows, _left} = Earnings.convert(raw, currency, FX.table(Date.add(from, -10), last))
        history_from = history_from(ctx)
        names = ctx |> Query.apps(nil) |> Map.new(&{&1.id, &1.name})

        progress = fn goal, app_id ->
          scoped = if app_id, do: Enum.filter(rows, &(&1.app_id == app_id)), else: rows

          daily =
            scoped
            |> Enum.group_by(& &1.date)
            |> Map.new(fn {d, l} -> {d, l |> Enum.map(&Decimal.to_float(&1.earnings)) |> Enum.sum()} end)

          achieved =
            daily
            |> Enum.filter(fn {d, _} -> Date.compare(d, month_from) != :lt end)
            |> Enum.map(&elem(&1, 1))
            |> Enum.sum()

          goal_value = goal_amount(goal, currency, last)

          %{
            app_id: app_id,
            name: app_id && Map.get(names, app_id, app_id),
            goal: goal_value,
            achieved: Float.round(achieved * 1.0, 2),
            forecast: Goals.forecast(achieved, daily, last_day: last, history_from: history_from),
            share: if(goal_value && goal_value > 0, do: achieved / goal_value)
          }
        end

        %{
          month: month,
          last_day: last,
          currency: currency,
          total: goals.total && progress.(goals.total, nil),
          apps:
            goals.apps
            |> Enum.filter(fn {app_id, _} -> Actor.can_access_app?(actor, app_id) or actor.app_ids == :all end)
            |> Enum.map(fn {app_id, goal} -> progress.(goal, app_id) end)
            |> Enum.sort_by(&(&1.name || ""))
        }
      end)
    end
  end

  # A goal set in another currency (the team currency changed later) is converted on the last day.
  defp goal_amount(%{amount: amount, currency: currency}, currency, _last), do: Decimal.to_float(amount)

  defp goal_amount(%{amount: amount, currency: from}, to, last) do
    case FX.convert(FX.table(Date.add(last, -10), last), amount, from, to, last) do
      {:ok, value} -> Decimal.to_float(value)
      :error -> nil
    end
  end

  # The first day with any sales data: the forecast needs enough history before it says anything.
  defp history_from(ctx), do: MetriOwl.Sales.ChartQuery.first_sales_day(ctx)
end
