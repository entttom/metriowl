defmodule MetriOwl.Public.HomeSummary do
  @moduledoc """
  The compact overview of `GET /api/v1/home/summary` (`home_summary_get`): in one call what the home screen and the
  widgets of the mobile apps show. It only puts together functions of the areas; every block is computed for the
  apps the actor may see and appears only with its permission:

  | block | content | needs |
  |---|---|---|
  | `reviews` | open, assigned to me, overdue, due today; `top`: up to three reviews in work-queue order (`MetriOwl.Reviews.WorkQueue.home/2`) | `reviews:read` |
  | `approvals` | drafts awaiting approval; `top`: the three longest waiting (`MetriOwl.Reviews.Approvals.summary/2`) | `reviews:publish` and the admin role (who approves in the web) |
  | `support` | open conversations, unread for me; `top`: the three newest unread (`MetriOwl.Public.Contracts.support_summary/0`) | `support:read` |
  | `rating` | average and number of reviews of the last 30 days with the change against the 30 days before, response rate of the last 30 days, 14 daily values (UTC days) (`MetriOwl.Intelligence.Analytics.page_data/5`) | `reviews:read` |
  | `sales` | units of the last delivered report day with 14 daily values ending on that day (`MetriOwl.Sales.Home.last_day/2`, `MetriOwl.Sales.Metrics.overview/3`); with financial access also earnings (converted into the team currency, `MetriOwl.Sales.Charts.build/4`) and the monthly goal (`MetriOwl.Sales.Home.goal_progress/2`), otherwise `amountsWithheld: true` | `sales:read`; amounts `Actor.financial?/1` |

  A `top` entry carries `kind`, `id`, `appId`, `appName`, a short `preview` of the text and the time `at`; reviews and
  approvals also the stars (`rating`). The change of a sales figure (`change`, a ratio: `0.1` = +10 %) compares the
  last day with the same weekday one week earlier (`previous`), like the day tile of the web overview.

  Settings of the widgets (all optional; without them the answer stays as above):

  | option | effect |
  |---|---|
  | `:app_ids` | several apps (wins over `:app_id`); every block counts only them |
  | `:rating_days` | 7, 30, 90 or 365 days for `rating` instead of 30 |
  | `:top_scope` | `"auto"` (default), `"mine"` or `"open"`: which reviews `reviews.top` lists |
  | `:top_limit` | 1 to 6 entries in every `top` instead of 3 |
  | `:figure_metric`, `:figure_period` | adds the block `figure`: one sales measure of `MetriOwl.Sales.Charts` (#{Enum.join(~w(earnings refunds mrr units_sold downloads installs new_subscriptions active_subscriptions cancellations), ", ")}) over `last_day`, `7d`, `30d`, `90d`, `month` (the month of the last report day so far) or `365d` (default `last_day`), all ending on the last delivered report day: `metric` (what was computed: a money measure becomes `units_sold` without financial access), `requested_metric`, `money`, `currency` (money only), `period`, `from`, `to`, `value`, `previous` (the period of the same length before), `change` (ratio) and `trend` (daily values, weekly for `365d`; 14 days for `last_day`) |

  Options of `build/2`: the settings above, `:app_id` (one app; `{:error, :not_found}` when the actor cannot see it
  or any app of `:app_ids`) and `:now` (fixed time, tests).
  """

  alias MetriOwl.{Actor, Tenancy}
  alias MetriOwl.Intelligence.Analytics
  alias MetriOwl.Notifications.Core, as: Notifications
  alias MetriOwl.Public.Contracts
  alias MetriOwl.Reviews.{App, Approvals, WorkQueue}
  alias MetriOwl.Sales
  alias MetriOwl.Sales.{Charts, Filters, Metrics}

  @top 3
  @preview 140
  @rating_days 30
  @trend_days 14
  @day_ms 86_400_000

  @rating_choices [7, 30, 90, 365]
  @top_scopes ~w(auto mine open)
  @figure_metrics ~w(earnings refunds mrr units_sold downloads installs new_subscriptions active_subscriptions
    cancellations)
  @money_figures ~w(earnings refunds mrr)
  @figure_periods ~w(last_day 7d 30d 90d month 365d)

  @doc "Choices of the widget settings, for the API schema."
  def choices do
    %{
      rating_days: @rating_choices,
      top_scope: @top_scopes,
      figure_metric: @figure_metrics,
      figure_period: @figure_periods
    }
  end

  @doc "The overview for `actor` (see moduledoc): `{:ok, map}` or `{:error, :not_found}` for an unknown `app_id`."
  @spec build(Actor.t(), keyword()) :: {:ok, map()} | {:error, :not_found}
  def build(%Actor{} = actor, opts \\ []) do
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)
    several = app_list(Keyword.get(opts, :app_ids))
    app_id = if several, do: nil, else: blank_to_nil(Keyword.get(opts, :app_id))
    app_ids = several || (app_id && [app_id])
    apps = accessible_apps(actor)

    if app_ids && not Enum.all?(app_ids, &Map.has_key?(apps, &1)) do
      {:error, :not_found}
    else
      figure_metric = choice(Keyword.get(opts, :figure_metric), @figure_metrics, nil)

      ctx = %{
        actor: actor,
        now: now,
        app_id: app_id,
        app_ids: app_ids,
        apps: apps,
        ids: app_ids || Map.keys(apps),
        rating_days: choice(Keyword.get(opts, :rating_days), @rating_choices, @rating_days),
        top_scope: choice(Keyword.get(opts, :top_scope), @top_scopes, "auto"),
        limit: opts |> Keyword.get(:top_limit, @top) |> limit(),
        figure_metric: figure_metric,
        figure_period: choice(Keyword.get(opts, :figure_period), @figure_periods, "last_day")
      }

      summary =
        %{generated_at: now, app_id: app_id}
        |> then(&if(several, do: Map.put(&1, :app_ids, several), else: &1))
        |> put_block(:reviews, permitted?(actor, "reviews:read"), fn -> reviews(ctx) end)
        |> put_block(:approvals, approver?(actor), fn -> approvals(ctx) end)
        |> put_block(:support, permitted?(actor, "support:read") and support_available?(), fn -> support(ctx) end)
        |> put_block(:rating, permitted?(actor, "reviews:read"), fn -> rating(ctx) end)
        |> put_block(:sales, permitted?(actor, "sales:read"), fn -> sales(ctx) end)
        |> put_block(:figure, figure_metric != nil and permitted?(actor, "sales:read"), fn -> figure(ctx) end)

      {:ok, summary}
    end
  end

  defp app_list(ids) when is_list(ids) do
    case ids |> Enum.map(&blank_to_nil/1) |> Enum.reject(&is_nil/1) |> Enum.uniq() do
      [] -> nil
      list -> list
    end
  end

  defp app_list(ids) when is_binary(ids), do: ids |> String.split(",") |> app_list()
  defp app_list(_ids), do: nil

  defp choice(value, allowed, default) do
    value = if is_binary(value) and Enum.all?(allowed, &is_integer/1), do: parse_int(value), else: value
    if value in allowed, do: value, else: default
  end

  defp parse_int(value) do
    case Integer.parse(String.trim(value)) do
      {int, ""} -> int
      _ -> nil
    end
  end

  defp limit(value) when is_integer(value), do: value |> max(1) |> min(6)
  defp limit(value) when is_binary(value), do: value |> parse_int() |> then(&if(&1, do: limit(&1), else: @top))
  defp limit(_value), do: @top

  defp put_block(summary, _key, false, _fun), do: summary

  defp put_block(summary, key, true, fun) do
    case fun.() do
      nil -> summary
      block -> Map.put(summary, key, block)
    end
  end

  defp permitted?(actor, permission), do: Actor.tenant_member?(actor) and Actor.permitted?(actor, permission)

  # Approvals are decided by admins in the web; the API also needs `reviews:publish`.
  defp approver?(actor), do: permitted?(actor, "reviews:publish") and Actor.admin?(actor)

  defp support_available? do
    module = Contracts.support_summary()

    Code.ensure_loaded?(module) and
      (function_exported?(module, :home_summary, 2) or function_exported?(module, :home_summary, 3))
  end

  defp accessible_apps(actor) do
    App
    |> Ash.Query.select([:id, :name])
    |> Ash.read!(Tenancy.opts(actor))
    |> Map.new(&{&1.id, &1.name})
  end

  # ------------------------------------------------------------------------------------------------ reviews

  defp reviews(ctx) do
    %{actor: actor, now: now} = ctx

    day_end =
      if is_binary(actor.user_id), do: Notifications.local_day_end(actor.tenant_id, actor.user_id, now)

    counts =
      WorkQueue.home(actor,
        app_ids: ctx.app_ids,
        scope: ctx.top_scope,
        now: now,
        day_end: day_end,
        limit: ctx.limit
      )

    %{
      open: counts.open,
      mine: counts.mine,
      overdue: counts.overdue,
      due_today: counts.due_today,
      top_scope: counts.top_scope,
      top:
        Enum.map(counts.top, fn review ->
          %{
            kind: "review",
            id: review.id,
            app_id: review.app_id,
            app_name: app_name(ctx, review),
            rating: review.rating,
            preview: preview(review.body, review.title),
            due_at: review.sla_due_at,
            at: review.apple_created_at || review.created_at
          }
        end)
    }
  end

  defp app_name(ctx, review) do
    case review.app do
      %{name: name} -> name
      _ -> Map.get(ctx.apps, review.app_id)
    end
  end

  # ------------------------------------------------------------------------------------------------ approvals

  defp approvals(ctx) do
    case Approvals.summary(ctx.actor, app_ids: ctx.app_ids, limit: ctx.limit) do
      %{pending: pending, top: drafts} ->
        %{
          pending: pending,
          top:
            Enum.map(drafts, fn draft ->
              review = draft.review

              %{
                kind: "approval",
                id: draft.id,
                review_id: draft.review_id,
                app_id: review.app_id,
                app_name: app_name(ctx, review),
                rating: review.rating,
                preview: preview(draft.body, nil),
                at: draft.approval_requested_at || draft.created_at
              }
            end)
        }

      _ ->
        nil
    end
  end

  # ------------------------------------------------------------------------------------------------ support

  defp support(ctx) do
    visible = MapSet.new(ctx.ids)

    case support_result(ctx) do
      %{} = result ->
        %{
          open: field(result, :open) || 0,
          unread: field(result, :unread) || 0,
          top:
            result
            |> field(:top)
            |> List.wrap()
            |> Enum.map(fn item ->
              app_id = field(item, :app_id) || field(item, :appId)

              %{
                kind: "support",
                id: field(item, :id),
                app_id: app_id,
                app_name: Map.get(ctx.apps, app_id),
                preview: preview(field(item, :preview), nil),
                at: field(item, :at)
              }
            end)
            # A second net: never an entry of an app the actor cannot see.
            |> Enum.filter(&MapSet.member?(visible, &1.app_id))
            |> Enum.take(ctx.limit)
        }

      _ ->
        nil
    end
  end

  # One app keeps the plain id the contract always took; several go as a list. A module with `home_summary/3` gets
  # the number of entries.
  defp support_result(ctx) do
    module = Contracts.support_summary()

    scope =
      case ctx.app_ids do
        [one] -> one
        ids -> ids
      end

    if function_exported?(module, :home_summary, 3) and ctx.limit != @top,
      do: module.home_summary(ctx.actor, scope, limit: ctx.limit),
      else: module.home_summary(ctx.actor, scope)
  end

  defp field(map, key) when is_map(map), do: Map.get(map, key, Map.get(map, Atom.to_string(key)))
  defp field(_map, _key), do: nil

  # ------------------------------------------------------------------------------------------------ rating

  # Days are UTC days like the 7-day view of the analytics page (`MetriOwl.Insights.AnalyticsData.buckets/1`).
  defp rating(ctx) do
    today = DateTime.to_date(ctx.now)
    days = Enum.map((@trend_days - 1)..0//-1, &Date.add(today, -&1))

    buckets =
      Enum.map(days, fn day ->
        to =
          day
          |> NaiveDateTime.new!(~T[23:59:59.999])
          |> DateTime.from_naive!("Etc/UTC")
          |> DateTime.to_unix(:millisecond)

        %{from: to - @day_ms, to: to}
      end)

    data = Analytics.page_data(ctx.actor.tenant_id, ctx.ids, ctx.rating_days, buckets, now: ctx.now)
    %{cur: cur, prev: prev} = data
    average = if cur.total > 0, do: Float.round(cur.average_rating * 1.0, 2)
    previous = if prev.total > 0, do: Float.round(prev.average_rating * 1.0, 2)

    %{
      days: ctx.rating_days,
      count: cur.total,
      average: average,
      previous_average: previous,
      change: if(average && previous, do: Float.round(average - previous, 2)),
      response_rate: if(cur.total > 0, do: Float.round(cur.response_rate * 1.0, 4)),
      trend:
        days
        |> Enum.zip(data.buckets)
        |> Enum.map(fn {day, stats} ->
          %{
            date: day,
            count: stats.count,
            average: if(stats.count > 0, do: Float.round(stats.rating_sum / stats.count, 2))
          }
        end)
    }
  end

  # ------------------------------------------------------------------------------------------------ sales

  @units ~w(units_sold downloads installs)a

  defp sales(ctx) do
    %{actor: actor} = ctx
    today = Filters.pacific_date(ctx.now)
    last = Sales.Home.last_day(actor, today: today)
    from = Date.add(last, -(@trend_days - 1))
    scope = Sales.Access.scope(actor)
    financial? = Actor.financial?(actor)

    params = %{from: from, to: last, granularity: :day, compare: :none, apps: ctx.app_ids}
    filters = Filters.normalize_filters(params, today: today, allowed_app_ids: scope.app_ids)
    series = actor |> Metrics.overview(filters, today: today) |> Map.get(:series, []) |> by_day()
    days = Enum.map(Date.range(from, last), & &1)

    block = %{
      last_day: last,
      amounts_withheld: not financial?,
      units:
        Map.new(@units, fn key ->
          values = Enum.map(days, &get_in(series, [&1, key]))
          {key, change_of(values)}
        end),
      trend:
        Enum.map(days, fn day ->
          entry = Map.get(series, day, %{})
          Map.merge(%{date: day, complete: Map.get(entry, :complete, false)}, Map.take(entry, @units))
        end)
    }

    if financial?, do: Map.merge(block, money(ctx, filters, days, last, today)), else: block
  end

  defp by_day(series), do: Map.new(series, &{&1.date, &1})

  defp money(ctx, filters, days, last, today) do
    target = Sales.Preferences.target_currency(ctx.actor)

    chart =
      Charts.build(
        ctx.actor,
        %{filters | amounts: "converted"},
        %{"metric" => "earnings", "split" => "none", "granularity" => "day", "compare" => "none", "releases" => "off"},
        target: target,
        today: today
      )

    by_date = chart.buckets |> Enum.map(& &1.date) |> Enum.zip(chart.totals) |> Map.new()
    values = Enum.map(days, &Map.get(by_date, &1))

    %{
      earnings:
        values
        |> change_of()
        |> Map.merge(%{
          currency: chart.currency || target,
          trend: days |> Enum.zip(values) |> Enum.map(fn {day, value} -> %{date: day, value: round_money(value)} end)
        })
        |> Map.update!(:value, &round_money/1)
        |> Map.update!(:previous, &round_money/1),
      goal: goal(ctx, last, today)
    }
  end

  defp goal(ctx, last, today) do
    progress = Sales.Home.goal_progress(ctx.actor, last_day: last, today: today)

    entry =
      case {progress, ctx.app_ids} do
        {%{total: total}, nil} -> total
        {%{apps: apps}, ids} -> apps |> Enum.filter(&(&1.app_id in ids)) |> combined_goal()
        _ -> nil
      end

    entry &&
      %{
        month: progress.month,
        currency: progress.currency,
        goal: entry.goal,
        achieved: entry.achieved,
        forecast: entry.forecast,
        share: entry.share
      }
  end

  defp combined_goal([]), do: nil
  defp combined_goal([one]), do: one

  defp combined_goal(entries) do
    goal = sum_of(entries, :goal)
    achieved = sum_of(entries, :achieved)

    %{
      goal: goal,
      achieved: achieved,
      forecast: sum_of(entries, :forecast),
      share: if(is_number(goal) and goal > 0 and is_number(achieved), do: Float.round(achieved / goal, 4))
    }
  end

  defp sum_of(entries, key) do
    case entries |> Enum.map(&number(Map.get(&1, key))) |> Enum.filter(&is_number/1) do
      [] -> nil
      values -> Enum.sum(values)
    end
  end

  # ------------------------------------------------------------------------------------------------ figure

  # One measure chosen in a widget, over a period that ends on the last delivered report day, against the period of
  # the same length before it.
  defp figure(ctx) do
    %{actor: actor} = ctx
    financial? = Actor.financial?(actor)
    metric = if ctx.figure_metric in @money_figures and not financial?, do: "units_sold", else: ctx.figure_metric
    today = Filters.pacific_date(ctx.now)
    last = Sales.Home.last_day(actor, today: today)
    {from, to} = period_range(ctx.figure_period, last)
    weekly? = ctx.figure_period == "365d"
    target = Sales.Preferences.target_currency(actor)
    scope = Sales.Access.scope(actor)

    chart = fn range_from, compare ->
      params = %{
        from: range_from,
        to: to,
        granularity: if(weekly?, do: :week, else: :day),
        compare: String.to_existing_atom(compare),
        apps: ctx.app_ids
      }

      filters = Filters.normalize_filters(params, today: today, allowed_app_ids: scope.app_ids)

      settings = %{
        "metric" => metric,
        "split" => "none",
        "granularity" => if(weekly?, do: "week", else: "day"),
        "compare" => compare,
        "releases" => "off"
      }

      Charts.build(actor, %{filters | amounts: "converted"}, settings, target: target, today: today)
    end

    period = chart.(from, "previous_period")
    trend = if ctx.figure_period == "last_day", do: chart.(Date.add(last, -(@trend_days - 1)), "none"), else: period
    money? = period.money? == true
    value = figure_value(period.total, money?)
    previous = figure_value(period.previous_total, money?)

    %{
      metric: period.metric,
      requested_metric: ctx.figure_metric,
      money: money?,
      currency: if(money?, do: period.currency || target),
      period: ctx.figure_period,
      from: from,
      to: to,
      value: value,
      previous: previous,
      change:
        if(is_number(value) and is_number(previous) and previous != 0,
          do: Float.round((value - previous) / previous, 4)
        ),
      trend:
        trend.buckets
        |> Enum.zip(trend.totals)
        |> Enum.map(fn {bucket, total} -> %{date: bucket.date, value: figure_value(total, money?)} end)
    }
  end

  defp period_range("last_day", last), do: {last, last}
  defp period_range("month", last), do: {Date.beginning_of_month(last), last}

  defp period_range(period, last) do
    {days, "d"} = Integer.parse(period)
    {Date.add(last, -(days - 1)), last}
  end

  defp figure_value(value, money?) do
    case number(value) do
      nil -> nil
      number when money? -> Float.round(number * 1.0, 2)
      number -> number |> round() |> trunc()
    end
  end

  defp number(%Decimal{} = value), do: Decimal.to_float(value)
  defp number(value) when is_number(value), do: value
  defp number(_value), do: nil

  # The last value of a 14-day series against the same weekday one week earlier.
  defp change_of(values) do
    value = List.last(values)
    previous = Enum.at(values, -8)

    %{
      value: value,
      previous: previous,
      change:
        if(is_number(value) and is_number(previous) and previous != 0,
          do: Float.round((value - previous) / previous, 4)
        )
    }
  end

  defp round_money(value) when is_number(value), do: Float.round(value * 1.0, 2)
  defp round_money(_value), do: nil

  # ------------------------------------------------------------------------------------------------ helpers

  defp preview(text, fallback) do
    text = if blank?(text), do: fallback, else: text

    case text && text |> String.replace(~r/\s+/u, " ") |> String.trim() do
      nil ->
        ""

      clean ->
        if String.length(clean) > @preview,
          do: (clean |> String.slice(0, @preview - 1) |> String.trim_trailing()) <> "…",
          else: clean
    end
  end

  defp blank?(text), do: not is_binary(text) or String.trim(text) == ""

  defp blank_to_nil(value) when is_binary(value), do: if(String.trim(value) == "", do: nil, else: String.trim(value))
  defp blank_to_nil(_value), do: nil
end
