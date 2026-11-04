defmodule ReviewRelay.Sales.Metrics do
  @moduledoc """
  Read model of the sales area: KPIs, series, breakdowns, funnel, subscriptions, payouts and the availability of the
  data. **Owner: intelligence agent (3). Consumer: UI agent (5), `Sales.Reports`, `Sales.Export`, `Sales.Insights`.**
  The shapes below are the contract with the UI. Every read function also takes an optional `opts` keyword list (`today:`,
  a `Date`, for tests); see `ReviewRelay.Sales.Rollup` for the exact counting rules.

  ## Rules for every function

  * First argument is the actor (`%ReviewRelay.Actor{}`), second the normalised filters (`ReviewRelay.Sales.Filters`,
    use `normalize_filters/2`). Results are plain maps/lists, never Ash structs, never `Decimal`s outside `Money.t()`.
  * Restrict to `Sales.Access.scope(actor).app_ids` (and to `filters.app_ids` within that) in **every** query – the
    raw-SQL aggregations bypass Ash policies. `app_ids == []` returns empty results.
  * Money keys (`proceeds`, `revenue`, `refund_proceeds`, payouts, anything `Money.t()`) are **omitted** unless
    `Sales.Access.financial?(actor)`. Counts (downloads, units sold, transactions) are not financial.
  * Missing data is `nil` ("—"), never `0` (see `ReviewRelay.Sales.Kpis`); `availability` explains why.
  * Currencies are never converted; `filters.currency` only restricts which currency's money is returned.
  * Dates are Apple report days (Pacific time).
  * Sources: downloads/units/transactions/proceeds from `SalesDaily` (rebuilt from facts), impressions/page views from
    `SalesEngagement`, payouts from `SalesFinanceLine`, subscriptions from the two subscription resources. App rows
    without an app assignment (`app_id == nil`) are not part of any app figure.

  ## Shapes

  * `t:Filters.t/0` – the filters; `t:Kpis.t/0` / `t:Kpis.delta/0` – figures and change (see `ReviewRelay.Sales.Kpis`
    for the exact meaning of each key); `t:Availability.t/0` – data availability.
  * `t:bucket/0` – `Kpis` plus the bucket span (`date`, `period_end`, `days`, `partial`, `complete`). `complete` is
    `true` when every day of the bucket has imported data; incomplete buckets must be drawn as such (hatched/dashed)
    and must never be used as an insight baseline.
  * `t:overview/0` – current KPIs, previous KPIs (per `filters.compare`), delta, series, previous series aligned by
    index (`Filters.buckets/3` for both ranges), the currencies present in the period.
  * Breakdown rows (`by_country`, `by_platform`, `by_product`) carry the KPI keys plus the dimension; sorted by
    `downloads` descending (then `units_sold`, then name), `nil` last. `share_of_downloads` is a ratio.
    `impressions`/`page_views` are only filled where the analytics data has the dimension (country: yes; platform:
    no, product: per app); otherwise `nil`.
  """

  alias ReviewRelay.Actor
  alias ReviewRelay.Sales.{Access, Availability, Filters, Kpis, Money, Query, Rollup, Stats}

  @type text :: %{de: String.t(), en: String.t()}
  @type app_ref :: %{id: String.t(), name: String.t(), apple_id: String.t() | nil, bundle_id: String.t() | nil}

  @type bucket :: %{
          required(Kpis.count_key()) => non_neg_integer() | nil,
          optional(Kpis.money_key()) => Money.t() | nil,
          required(:date) => Date.t(),
          required(:period_end) => Date.t(),
          required(:days) => pos_integer(),
          required(:partial) => boolean(),
          required(:complete) => boolean()
        }

  @type overview :: %{
          filters: Filters.t(),
          financial?: boolean(),
          kpis: %{current: Kpis.t(), previous: Kpis.t() | nil, delta: Kpis.delta() | nil},
          previous_range: {Date.t(), Date.t()} | nil,
          series: [bucket()],
          previous_series: [bucket()],
          currencies: [String.t()],
          availability: Availability.t()
        }

  @type country_row :: %{
          required(:country) => String.t(),
          required(:share_of_downloads) => float() | nil,
          required(Kpis.count_key()) => non_neg_integer() | nil,
          optional(Kpis.money_key()) => Money.t() | nil
        }

  @type platform_row :: %{
          required(:platform) => String.t(),
          required(:share_of_downloads) => float() | nil,
          required(Kpis.count_key()) => non_neg_integer() | nil,
          optional(Kpis.money_key()) => Money.t() | nil
        }

  @typedoc "`kind` is a `ProductKinds` kind of the product (`app`, `iap`, `subscription`, `bundle`, `other` for `SalesProduct.kind`)."
  @type product_row :: %{
          required(:sku) => String.t(),
          required(:apple_identifier) => String.t() | nil,
          required(:title) => String.t() | nil,
          required(:kind) => String.t(),
          required(:parent_sku) => String.t() | nil,
          required(:app) => app_ref() | nil,
          required(:share_of_downloads) => float() | nil,
          required(Kpis.count_key()) => non_neg_integer() | nil,
          optional(Kpis.money_key()) => Money.t() | nil
        }

  @type apps_overview_row :: %{
          app: app_ref(),
          kpis: Kpis.t(),
          delta: Kpis.delta() | nil,
          sparkline_metric: :downloads,
          sparkline: [non_neg_integer() | nil],
          availability: Availability.t()
        }

  @typedoc """
  Ratios are `nil` when a side is missing or zero. `view_rate = page_views / impressions`,
  `download_rate = first_downloads / page_views` (Analytics counts, **not** Apple's "conversion rate", which uses unique
  device impressions); `formulas` carries the texts the UI must show next to the figures.
  """
  @type conversion :: %{
          view_rate: float() | nil,
          download_rate: float() | nil,
          formulas: %{view_rate: text(), download_rate: text()},
          previous: %{view_rate: float() | nil, download_rate: float() | nil} | nil,
          note: text() | nil
        }

  @type funnel_bucket :: %{
          date: Date.t(),
          period_end: Date.t(),
          days: pos_integer(),
          partial: boolean(),
          complete: boolean(),
          impressions: non_neg_integer() | nil,
          page_views: non_neg_integer() | nil,
          first_downloads: non_neg_integer() | nil,
          redownloads: non_neg_integer() | nil,
          view_rate: float() | nil,
          download_rate: float() | nil
        }

  @type funnel_country_row :: %{
          country: String.t(),
          impressions: non_neg_integer() | nil,
          page_views: non_neg_integer() | nil,
          first_downloads: non_neg_integer() | nil,
          redownloads: non_neg_integer() | nil,
          view_rate: float() | nil,
          download_rate: float() | nil
        }

  @typedoc """
  Funnel from **Analytics reports only** (impressions, page views and the downloads of the same report), so that the
  ratios are internally consistent; the totals can differ from `overview.kpis.downloads` (Sales reports) and the UI
  says so. `downloads = first_downloads + redownloads`.
  """
  @type funnel :: %{
          filters: Filters.t(),
          impressions: non_neg_integer() | nil,
          page_views: non_neg_integer() | nil,
          first_downloads: non_neg_integer() | nil,
          redownloads: non_neg_integer() | nil,
          downloads: non_neg_integer() | nil,
          conversion: conversion(),
          series: [funnel_bucket()],
          by_country: [funnel_country_row()],
          availability: Availability.t()
        }

  @typedoc """
  Subscription **counts** (not financial). `events.totals` maps the Apple event name (`"Subscribe"`, `"Renew"`,
  `"Cancel"`, `"Reactivate"`, ...) to the summed quantity; `events.series` has one entry per bucket with the same
  `counts` map. `states` is the latest known state (`as_of`) of the period: active standard/intro/promo subscriptions,
  billing retry, grace period and `subscribers`; `states.series` the same per bucket (last day of the bucket).
  """
  @type subscriptions :: %{
          filters: Filters.t(),
          events: %{
            totals: %{String.t() => integer()},
            series: [%{date: Date.t(), period_end: Date.t(), counts: %{String.t() => integer()}}],
            by_subscription: [
              %{subscription_apple_id: String.t(), name: String.t() | nil, counts: %{String.t() => integer()}}
            ]
          },
          states: %{
            as_of: Date.t() | nil,
            active_standard: non_neg_integer() | nil,
            active_intro: non_neg_integer() | nil,
            active_promo: non_neg_integer() | nil,
            billing_retry: non_neg_integer() | nil,
            grace_period: non_neg_integer() | nil,
            subscribers: non_neg_integer() | nil,
            series: [
              %{
                date: Date.t(),
                period_end: Date.t(),
                active_standard: non_neg_integer() | nil,
                active_intro: non_neg_integer() | nil,
                active_promo: non_neg_integer() | nil,
                billing_retry: non_neg_integer() | nil,
                grace_period: non_neg_integer() | nil,
                subscribers: non_neg_integer() | nil
              }
            ]
          },
          availability: Availability.t()
        }

  @typedoc """
  One Apple **fiscal month** of the Finance reports (`SalesFinanceLine`). `earnings` = sum of
  `extended_partner_share` per partner share currency (returns are negative); this is what Apple reports as earned, **not**
  a bank payment (the API does not expose payments; the UI says so). `report_available: false` means Apple has not
  published the report (yet) or the actor's key may not read finance data – then `earnings` is `nil`.
  """
  @type payout_month :: %{
          fiscal_month: String.t(),
          report_available: boolean(),
          regions: [String.t()],
          lines: non_neg_integer(),
          quantity: integer() | nil,
          earnings: Money.t() | nil,
          returns: Money.t() | nil,
          by_app: [%{app: app_ref() | nil, title: String.t() | nil, quantity: integer(), earnings: Money.t()}],
          by_country: [%{country: String.t(), quantity: integer(), earnings: Money.t()}]
        }

  @type payouts :: %{months: [payout_month()], availability: Availability.t(), note: text()}

  # ------------------------------------------------------------------------------------------------ filters

  @doc "See `ReviewRelay.Sales.Filters.normalize_filters/2`."
  @spec normalize_filters(map() | keyword(), keyword()) :: Filters.t()
  defdelegate normalize_filters(params, opts \\ []), to: Filters

  # ------------------------------------------------------------------------------------------------ reads

  @doc """
  KPIs of the period, the comparison period and the series (see the moduledoc). All reads take `today:` (a `Date`, the
  current Pacific day) in `opts` for tests; production code omits it.
  """
  @spec overview(Actor.t(), Filters.t(), keyword()) :: overview()
  def overview(actor, filters, opts \\ []) do
    with %{} = ctx <- Query.ctx(actor, opts), %{} = q <- Query.params(ctx, filters) do
      prev_range = Filters.compare_range(filters)
      range = {filters.from, filters.to}
      data = load(ctx, q, range, prev_range)
      current = period(data, filters, range, ctx.financial?)
      previous = prev_range && period(data, filters, prev_range, ctx.financial?)
      comparable? = previous && not Rollup.empty_kpis?(previous.kpis)

      %{
        filters: filters,
        financial?: ctx.financial?,
        kpis: %{
          current: current.kpis,
          previous: previous && previous.kpis,
          delta: if(comparable?, do: Kpis.delta(current.kpis, previous.kpis))
        },
        previous_range: prev_range,
        series: current.series,
        previous_series: (previous && previous.series) || [],
        currencies:
          if(ctx.financial? and rows_in?(data, range), do: currencies(data, range, filters.currency), else: []),
        availability: availability_for(ctx, data, range)
      }
    else
      reason -> empty_overview(actor, filters, unavailable(reason))
    end
  end

  defp empty_overview(actor, filters, availability) do
    financial? = Access.financial?(actor)

    %{
      filters: filters,
      financial?: financial?,
      kpis: %{current: Kpis.empty(financial?), previous: nil, delta: nil},
      previous_range: Filters.compare_range(filters),
      series: [],
      previous_series: [],
      currencies: [],
      availability: availability
    }
  end

  @doc "Breakdown by country (`Kpis` keys + `country`, `share_of_downloads`), at most 250 rows."
  @spec by_country(Actor.t(), Filters.t(), keyword()) :: [country_row()]
  def by_country(actor, filters, opts \\ []) do
    with %{} = ctx <- Query.ctx(actor, opts), %{} = q <- Query.params(ctx, filters) do
      {rows, eng} =
        Query.run(ctx, fn ->
          {Query.dimension_rows(ctx, q, filters.from, filters.to, :country),
           Query.engagement_by_country(ctx, q, filters.from, filters.to)}
        end)

      eng_by_country =
        eng
        |> Enum.group_by(& &1.country)
        |> Map.new(fn {country, list} ->
          {country, Enum.reduce(list, nil, &Rollup.add_eng(&2, &1.measure, &1.count))}
        end)

      rows
      |> breakdown(ctx, filters, eng_by_country)
      |> Enum.map(fn {dim, row} -> Map.put(row, :country, dim) end)
    else
      _ -> []
    end
  end

  @doc "Breakdown by platform (`ios`, `macos`, `tvos`, `visionos`, `other`)."
  @spec by_platform(Actor.t(), Filters.t(), keyword()) :: [platform_row()]
  def by_platform(actor, filters, opts \\ []) do
    with %{} = ctx <- Query.ctx(actor, opts), %{} = q <- Query.params(ctx, filters) do
      ctx
      |> Query.run(fn -> Query.dimension_rows(ctx, q, filters.from, filters.to, :platform) end)
      |> breakdown(ctx, filters, %{})
      |> Enum.map(fn {dim, row} -> Map.put(row, :platform, dim) end)
    else
      _ -> []
    end
  end

  # Groups rows by `dim`, adds KPIs and the share of downloads, sorts and limits.
  defp breakdown(rows, ctx, filters, eng_by_dim) do
    accs = rows |> Enum.group_by(& &1.dim) |> Map.new(fn {dim, list} -> {dim, Rollup.from_rows(list)} end)
    total = accs |> Map.values() |> Enum.map(&(&1.first + &1.re)) |> Enum.sum()

    accs
    |> Enum.map(fn {dim, acc} ->
      kpis = Rollup.kpis(acc, Map.get(eng_by_dim, dim), ctx.financial?, filters.currency)
      {dim, Map.put(kpis, :share_of_downloads, Stats.ratio(kpis.downloads, total))}
    end)
    |> Enum.sort_by(fn {dim, row} -> sort_key(row, dim) end)
    |> Enum.take(250)
  end

  defp sort_key(row, name) do
    {-(row.downloads || -1), -(row.units_sold || -1), name}
  end

  @doc "Breakdown by product (app, in-app purchase, subscription), at most 250 rows."
  @spec by_product(Actor.t(), Filters.t(), keyword()) :: [product_row()]
  def by_product(actor, filters, opts \\ []) do
    with %{} = ctx <- Query.ctx(actor, opts), %{} = q <- Query.params(ctx, filters) do
      {rows, products, eng} =
        Query.run(ctx, fn ->
          {Query.product_rows(ctx, q, filters.from, filters.to), Query.products(ctx),
           Query.engagement_rows(ctx, q, filters.from, filters.to)}
        end)

      apps = apps_by_id(ctx, rows |> Enum.map(& &1.app_id) |> Enum.uniq())
      eng_by_app = eng_per_app(eng)

      accs =
        rows
        |> Enum.group_by(&{&1.sku, &1.app_id})
        |> Map.new(fn {key, list} -> {key, {Rollup.from_rows(list), list}} end)

      total = accs |> Map.values() |> Enum.map(fn {acc, _} -> acc.first + acc.re end) |> Enum.sum()

      accs
      |> Enum.map(fn {{sku, app_id}, {acc, list}} ->
        product = Map.get(products, sku, %{})
        kind = product[:kind] || derived_kind(list)
        eng = if kind == "app", do: Map.get(eng_by_app, app_id)
        kpis = Rollup.kpis(acc, eng, ctx.financial?, filters.currency)

        Map.merge(kpis, %{
          sku: sku,
          apple_identifier: product[:apple_identifier] || first_value(list, :apple_identifier),
          title: first_value(list, :title) || product[:title],
          kind: kind,
          parent_sku: product[:parent_sku],
          app: Map.get(apps, app_id),
          share_of_downloads: Stats.ratio(kpis.downloads, total)
        })
      end)
      |> Enum.sort_by(&{-(&1.downloads || -1), -(&1.units_sold || -1), &1.title || &1.sku})
      |> Enum.take(250)
    else
      _ -> []
    end
  end

  defp derived_kind(rows) do
    kinds = rows |> Enum.map(& &1.kind) |> Enum.uniq()

    cond do
      Enum.any?(kinds, &(&1 in ["download", "redownload", "update"])) -> "app"
      "subscription" in kinds -> "subscription"
      "iap" in kinds -> "iap"
      true -> "other"
    end
  end

  defp first_value(rows, key), do: rows |> Enum.map(&Map.get(&1, key)) |> Enum.find(&(&1 not in [nil, ""]))

  defp apps_by_id(_ctx, []), do: %{}

  defp apps_by_id(ctx, ids) do
    ctx |> Query.run(fn -> Query.apps(ctx, ids) end) |> Map.new(&{&1.id, app_ref(&1)})
  end

  defp app_ref(app), do: %{id: app.id, name: app.name, apple_id: app.apple_id, bundle_id: app.bundle_id}

  defp eng_per_app(eng_rows) do
    eng_rows
    |> Enum.group_by(& &1.app_id)
    |> Map.new(fn {app_id, list} -> {app_id, Enum.reduce(list, nil, &Rollup.add_eng(&2, &1.measure, &1.count))} end)
  end

  @doc "One entry per accessible app (also apps without data: their KPIs are `nil`, `availability` says why)."
  @spec apps_overview(Actor.t(), Filters.t(), keyword()) :: [apps_overview_row()]
  def apps_overview(actor, filters, opts \\ []) do
    with %{} = ctx <- Query.ctx(actor, opts), %{} = q <- Query.params(ctx, filters) do
      prev_range = Filters.compare_range(filters)
      range = {filters.from, filters.to}
      data = load(ctx, q, range, prev_range)
      apps = Query.run(ctx, fn -> Query.apps(ctx, q.apps) end)
      buckets = Filters.buckets(filters.from, filters.to, filters.granularity)
      rows_by_app = Enum.group_by(data.sales_rows, & &1.app_id)
      eng_by_app = Enum.group_by(data.eng_rows, & &1.app_id)

      Enum.map(apps, fn app ->
        app_data =
          data
          |> Map.put(:sales_rows, Map.get(rows_by_app, app.id, []))
          |> Map.put(:eng_rows, Map.get(eng_by_app, app.id, []))
          |> index()

        current = period(app_data, filters, range, ctx.financial?)
        previous = prev_range && period(app_data, filters, prev_range, ctx.financial?)
        comparable? = previous && not Rollup.empty_kpis?(previous.kpis)
        has_rows? = rows_in?(app_data, range)

        %{
          app: app_ref(app),
          kpis: current.kpis,
          delta: if(comparable?, do: Kpis.delta(current.kpis, previous.kpis)),
          sparkline_metric: :downloads,
          sparkline: Enum.map(buckets, &bucket_downloads(app_data, &1, has_rows?)),
          availability: availability_for(ctx, app_data, range, app_presence(app_data, range, data.presence))
        }
      end)
    else
      _ -> []
    end
  end

  defp bucket_downloads(data, bucket, has_rows?) do
    dates = Rollup.days(bucket.date, bucket.period_end)
    covered? = Enum.any?(dates, &MapSet.member?(data.covered, &1))
    acc = Rollup.merge_all(Enum.map(dates, &Map.get(data.sales_by_day, &1)))

    cond do
      not has_rows? or not covered? -> nil
      acc -> acc.first + acc.re
      true -> 0
    end
  end

  defp app_presence(data, {from, to}, global) do
    rows = Enum.filter(data.sales_rows, &in_range?(&1.date, from, to))
    eng = Enum.filter(data.eng_rows, &in_range?(&1.date, from, to))

    %{
      global
      | sales_rows: length(rows),
        sales_max_date: rows |> Enum.map(& &1.date) |> Enum.max(Date, fn -> nil end),
        analytics_rows: length(eng),
        analytics_max_date: eng |> Enum.map(& &1.date) |> Enum.max(Date, fn -> nil end)
    }
  end

  @doc "Impressions to page views to downloads from the Analytics reports (see `t:funnel/0`)."
  @spec funnel(Actor.t(), Filters.t(), keyword()) :: funnel()
  def funnel(actor, filters, opts \\ []) do
    with %{} = ctx <- Query.ctx(actor, opts), %{} = q <- Query.params(ctx, filters) do
      prev_range = Filters.compare_range(filters)
      range = {filters.from, filters.to}
      data = load(ctx, q, range, prev_range)
      by_country = Query.run(ctx, fn -> Query.engagement_by_country(ctx, q, filters.from, filters.to) end)

      current_eng = period_eng(data, range)
      previous_eng = prev_range && period_eng(data, prev_range)
      previous = previous_eng && Rollup.rates(previous_eng)

      %{
        filters: filters,
        impressions: current_eng && Map.get(current_eng, :impression),
        page_views: current_eng && Map.get(current_eng, :page_view),
        first_downloads: current_eng && Map.get(current_eng, :first_time_download),
        redownloads: current_eng && Map.get(current_eng, :redownload),
        downloads: current_eng && downloads_of(current_eng),
        conversion:
          Map.merge(Rollup.rates(current_eng), %{
            formulas: formulas(),
            previous: previous,
            note: conversion_note(current_eng)
          }),
        series: funnel_series(data, filters),
        by_country: funnel_countries(by_country),
        availability: analytics_availability(ctx, data, range)
      }
    else
      reason -> empty_funnel(filters, unavailable(reason))
    end
  end

  defp empty_funnel(filters, availability) do
    %{
      filters: filters,
      impressions: nil,
      page_views: nil,
      first_downloads: nil,
      redownloads: nil,
      downloads: nil,
      conversion: %{view_rate: nil, download_rate: nil, formulas: formulas(), previous: nil, note: nil},
      series: [],
      by_country: [],
      availability: availability
    }
  end

  defp downloads_of(eng) do
    case {Map.get(eng, :first_time_download), Map.get(eng, :redownload)} do
      {nil, nil} -> nil
      {a, b} -> (a || 0) + (b || 0)
    end
  end

  defp conversion_note(nil), do: nil

  defp conversion_note(_eng) do
    %{
      de:
        "Verhältnisse aus Zählungen der Analytics-Berichte (nicht eindeutige Geräte); sie entsprechen nicht der Konversionsrate in App Store Connect. Eindeutige Zählungen sind über Quellentypen nicht additiv.",
      en:
        "Ratios of counts from the Analytics reports (not unique devices); they do not equal the conversion rate in App Store Connect. Unique counts are not additive across source types."
    }
  end

  defp period_eng(data, {from, to}) do
    data.eng_by_day
    |> Enum.filter(fn {date, _} -> in_range?(date, from, to) end)
    |> Enum.map(&elem(&1, 1))
    |> Rollup.merge_eng()
  end

  defp funnel_series(data, filters) do
    filters.from
    |> Filters.buckets(filters.to, filters.granularity)
    |> Enum.map(fn bucket ->
      dates = Rollup.days(bucket.date, bucket.period_end)
      eng = dates |> Enum.map(&Map.get(data.eng_by_day, &1)) |> Rollup.merge_eng()
      with_days = Enum.count(dates, &Map.has_key?(data.eng_by_day, &1))

      Map.merge(bucket, %{
        complete: with_days == bucket.days,
        impressions: eng && Map.get(eng, :impression),
        page_views: eng && Map.get(eng, :page_view),
        first_downloads: eng && Map.get(eng, :first_time_download),
        redownloads: eng && Map.get(eng, :redownload),
        view_rate: Rollup.rates(eng).view_rate,
        download_rate: Rollup.rates(eng).download_rate
      })
    end)
  end

  defp funnel_countries(rows) do
    rows
    |> Enum.group_by(& &1.country)
    |> Enum.map(fn {country, list} ->
      eng = Enum.reduce(list, nil, &Rollup.add_eng(&2, &1.measure, &1.count))
      rates = Rollup.rates(eng)

      %{
        country: country,
        impressions: Map.get(eng, :impression),
        page_views: Map.get(eng, :page_view),
        first_downloads: Map.get(eng, :first_time_download),
        redownloads: Map.get(eng, :redownload),
        view_rate: rates.view_rate,
        download_rate: rates.download_rate
      }
    end)
    |> Enum.sort_by(&{-((&1.first_downloads || 0) + (&1.redownloads || 0)), &1.country})
    |> Enum.take(250)
  end

  @doc "Subscription events and states (counts only, see `t:subscriptions/0`)."
  @spec subscriptions(Actor.t(), Filters.t(), keyword()) :: subscriptions()
  def subscriptions(actor, filters, opts \\ []) do
    with %{} = ctx <- Query.ctx(actor, opts), %{} = q <- Query.params(ctx, filters) do
      {events, states, presence, sources} =
        Query.run(ctx, fn ->
          {Query.subscription_events(ctx, q, filters.from, filters.to),
           Query.subscription_states(ctx, q, filters.from, filters.to),
           Query.presence(ctx, q, filters.from, filters.to), Query.sources(ctx)}
        end)

      buckets = Filters.buckets(filters.from, filters.to, filters.granularity)

      %{
        filters: filters,
        events: %{
          totals: sum_events(events),
          series:
            Enum.map(buckets, fn b ->
              %{
                date: b.date,
                period_end: b.period_end,
                counts: events |> Enum.filter(&in_range?(&1.date, b.date, b.period_end)) |> sum_events()
              }
            end),
          by_subscription: events_by_subscription(events)
        },
        states: states_result(states, buckets),
        availability: subscription_availability(sources, presence)
      }
    else
      reason -> empty_subscriptions(filters, unavailable(reason))
    end
  end

  defp empty_subscriptions(filters, availability) do
    %{
      filters: filters,
      events: %{totals: %{}, series: [], by_subscription: []},
      states: %{
        as_of: nil,
        active_standard: nil,
        active_intro: nil,
        active_promo: nil,
        billing_retry: nil,
        grace_period: nil,
        subscribers: nil,
        series: []
      },
      availability: availability
    }
  end

  defp sum_events(events),
    do: Enum.reduce(events, %{}, fn e, acc -> Map.update(acc, e.event, e.quantity, &(&1 + e.quantity)) end)

  defp events_by_subscription(events) do
    events
    |> Enum.group_by(& &1.subscription_apple_id)
    |> Enum.map(fn {id, list} ->
      %{subscription_apple_id: id, name: list |> Enum.map(& &1.name) |> Enum.find(& &1), counts: sum_events(list)}
    end)
    |> Enum.sort_by(&{-(&1.counts |> Map.values() |> Enum.sum()), &1.subscription_apple_id})
  end

  @state_keys ~w(active_standard active_intro active_promo billing_retry grace_period subscribers)a

  defp states_result([], _buckets) do
    %{
      as_of: nil,
      active_standard: nil,
      active_intro: nil,
      active_promo: nil,
      billing_retry: nil,
      grace_period: nil,
      subscribers: nil,
      series: []
    }
  end

  defp states_result(states, buckets) do
    latest = Enum.max_by(states, & &1.date, Date)

    series =
      Enum.map(buckets, fn b ->
        in_bucket = Enum.filter(states, &in_range?(&1.date, b.date, b.period_end))

        values =
          case in_bucket do
            [] -> Map.new(@state_keys, &{&1, nil})
            list -> list |> Enum.max_by(& &1.date, Date) |> Map.take(@state_keys)
          end

        Map.merge(%{date: b.date, period_end: b.period_end}, values)
      end)

    Map.merge(%{as_of: latest.date, series: series}, Map.take(latest, @state_keys))
  end

  @doc """
  Finance report earnings per fiscal month – **financial actors only**: everybody else (and `app_ids` outside the
  scope; finance data needs `app_ids == :all`) gets `{:error, :forbidden}`. The months overlapping `filters.from..to`
  are returned, newest first.
  """
  @spec payouts(Actor.t(), Filters.t(), keyword()) :: {:ok, payouts()} | {:error, :forbidden}
  def payouts(actor, filters, opts \\ []) do
    with true <- Access.financial?(actor),
         %{app_ids: :all} = ctx <- Query.ctx(actor, opts) do
      months = filters.from |> month_keys(filters.to) |> Enum.reverse()
      apps = filters.app_ids

      {rows, sources} =
        Query.run(ctx, fn ->
          {Query.finance_rows(ctx, apps, List.last(months), hd(months)), Query.sources(ctx)}
        end)

      app_refs = apps_by_id(ctx, rows |> Enum.map(& &1.app_id) |> Enum.reject(&is_nil/1) |> Enum.uniq())
      by_month = Enum.group_by(rows, & &1.fiscal_month)

      {:ok,
       %{
         months: Enum.map(months, &payout_month(&1, Map.get(by_month, &1, []), app_refs, filters.currency)),
         availability: finance_availability(sources, rows),
         note: payout_note()
       }}
    else
      _ -> {:error, :forbidden}
    end
  end

  defp payout_note do
    %{
      de:
        "Finanzberichte zeigen Verdienste je Apple-Geschäftsmonat, keine Banküberweisungen; Zahlungseingänge stellt die API nicht bereit.",
      en: "Finance reports show earnings per Apple fiscal month, not bank payments; the API does not expose payments."
    }
  end

  defp month_keys(from, to) do
    first = Date.beginning_of_month(from)

    first
    |> Stream.iterate(&Date.shift(&1, month: 1))
    |> Enum.take_while(&(Date.compare(&1, to) != :gt))
    |> Enum.map(&Calendar.strftime(&1, "%Y-%m"))
  end

  defp payout_month(month, [], _apps, _currency) do
    %{
      fiscal_month: month,
      report_available: false,
      regions: [],
      lines: 0,
      quantity: nil,
      earnings: nil,
      returns: nil,
      by_app: [],
      by_country: []
    }
  end

  defp payout_month(month, rows, app_refs, currency) do
    # The consolidated worldwide report (ZZ) already contains the regional ones: never add both.
    rows = if Enum.any?(rows, &(&1.region_code == "ZZ")), do: Enum.filter(rows, &(&1.region_code == "ZZ")), else: rows
    keep = fn money -> if currency, do: Map.take(money, [currency]), else: money end

    %{
      fiscal_month: month,
      report_available: true,
      regions: rows |> Enum.map(& &1.region_code) |> Enum.uniq() |> Enum.sort(),
      lines: rows |> Enum.map(& &1.lines) |> Enum.sum(),
      quantity: rows |> Enum.map(& &1.quantity) |> Enum.sum(),
      earnings: rows |> money_of() |> keep.(),
      returns: rows |> Enum.filter(&(&1.sale_or_return == "R")) |> money_of() |> keep.(),
      by_app:
        rows
        |> Enum.group_by(& &1.app_id)
        |> Enum.map(fn {app_id, list} ->
          %{
            app: Map.get(app_refs, app_id),
            title: list |> Enum.map(& &1.title) |> Enum.find(& &1),
            quantity: list |> Enum.map(& &1.quantity) |> Enum.sum(),
            earnings: list |> money_of() |> keep.()
          }
        end)
        |> Enum.sort_by(&{&1.title || "", &1.quantity}),
      by_country:
        rows
        |> Enum.group_by(& &1.country)
        |> Enum.map(fn {country, list} ->
          %{
            country: country,
            quantity: list |> Enum.map(& &1.quantity) |> Enum.sum(),
            earnings: list |> money_of() |> keep.()
          }
        end)
        |> Enum.sort_by(&{-&1.quantity, &1.country})
    }
  end

  defp money_of(rows), do: Money.sum_by_currency(rows, & &1.currency, & &1.earnings)

  @doc """
  Availability of the data for the filters (no figures). Cheap: the UI calls it for banners ("data through <date> PT",
  "stale", "connect a source"). See `ReviewRelay.Sales.Availability`.
  """
  @spec availability(Actor.t(), Filters.t(), keyword()) :: Availability.t()
  def availability(actor, filters, opts \\ []) do
    with %{} = ctx <- Query.ctx(actor, opts), %{} = q <- Query.params(ctx, filters) do
      range = {filters.from, filters.to}
      ctx |> load(q, range, nil) |> then(&availability_for(ctx, &1, range))
    else
      reason -> unavailable(reason)
    end
  end

  # ------------------------------------------------------------------------------------------------ loading

  @doc false
  # Loads the rows of `range` and `prev_range` (or `nil`) plus the coverage facts (sources, imported days); the
  # presence counts (availability) are those of `range`.
  def load(ctx, q, {rfrom, rto} = range, prev_range) do
    {from, to} = union_range(range, prev_range)

    {sales_rows, eng_rows, sources, row_days, import_days, presence} =
      Query.run(ctx, fn ->
        {Query.sales_rows(ctx, q, from, to), Query.engagement_rows(ctx, q, from, to), Query.sources(ctx),
         Query.sales_row_days(ctx, from, to), Query.import_days(ctx, from, to), Query.presence(ctx, q, rfrom, rto)}
      end)

    index(%{
      sales_rows: sales_rows,
      eng_rows: eng_rows,
      sources: sources,
      covered: covered_days(sources, MapSet.union(row_days, import_days), from, to),
      presence: presence,
      range: range
    })
  end

  defp index(data) do
    sales_by_day =
      data.sales_rows |> Enum.group_by(& &1.date) |> Map.new(fn {date, rows} -> {date, Rollup.from_rows(rows)} end)

    eng_by_day =
      Enum.reduce(data.eng_rows, %{}, fn row, acc ->
        Map.update(acc, row.date, %{row.measure => row.count}, &Rollup.add_eng(&1, row.measure, row.count))
      end)

    Map.merge(data, %{sales_by_day: sales_by_day, eng_by_day: eng_by_day})
  end

  defp union_range({from, to}, nil), do: {from, to}
  defp union_range({from, to}, {pfrom, pto}), do: {Rollup.min_date(from, pfrom), Rollup.max_date(to, pto)}

  @doc false
  # Days with imported data: days with sales rows or a complete import, plus the contiguous synced range of every
  # source that is not backfilling.
  def covered_days(sources, known_days, from, to) do
    earliest = Enum.min(known_days, Date, fn -> nil end)

    synced =
      for source <- sources,
          source.sales_enabled,
          source.status != "backfilling",
          through = source.sales_synced_through,
          start = source.history_from || earliest,
          day <- Rollup.days(Rollup.max_date(start, from), Rollup.min_date(through, to)),
          do: day

    known_days |> MapSet.union(MapSet.new(synced)) |> MapSet.filter(&in_range?(&1, from, to))
  end

  defp in_range?(date, from, to), do: Date.compare(date, from) != :lt and Date.compare(date, to) != :gt

  defp rows_in?(data, {from, to}), do: Enum.any?(data.sales_by_day, fn {date, _} -> in_range?(date, from, to) end)

  # ------------------------------------------------------------------------------------------------ periods

  @doc false
  # KPIs and bucket series of one range from loaded data.
  def period(data, filters, {from, to}, financial?) do
    has_rows? = rows_in?(data, {from, to})
    currency = filters.currency

    acc =
      if has_rows? do
        data.sales_by_day
        |> Enum.filter(fn {date, _} -> in_range?(date, from, to) end)
        |> Enum.map(&elem(&1, 1))
        |> Rollup.merge_all()
      end

    %{
      kpis: Rollup.kpis(acc, period_eng(data, {from, to}), financial?, currency),
      series:
        from
        |> Filters.buckets(to, filters.granularity)
        |> Enum.map(&bucket_entry(data, &1, has_rows?, financial?, currency))
    }
  end

  defp bucket_entry(data, bucket, has_rows?, financial?, currency) do
    dates = Rollup.days(bucket.date, bucket.period_end)
    covered_n = Enum.count(dates, &MapSet.member?(data.covered, &1))
    merged = Rollup.merge_all(Enum.map(dates, &Map.get(data.sales_by_day, &1)))

    acc =
      cond do
        not has_rows? -> nil
        covered_n == 0 and is_nil(merged) -> nil
        true -> merged || Rollup.new()
      end

    eng = dates |> Enum.map(&Map.get(data.eng_by_day, &1)) |> Rollup.merge_eng()

    bucket
    |> Map.put(:complete, covered_n == bucket.days)
    |> Map.merge(Rollup.kpis(acc, eng, financial?, currency))
  end

  defp currencies(data, {from, to}, currency) do
    acc =
      data.sales_by_day
      |> Enum.filter(fn {date, _} -> in_range?(date, from, to) end)
      |> Enum.map(&elem(&1, 1))
      |> Rollup.merge_all()

    Enum.filter(Rollup.currencies(acc), &(is_nil(currency) or &1 == currency))
  end

  # ------------------------------------------------------------------------------------------------ availability

  # Why a read has nothing to show: no tenant context (nothing connected) or no accessible app.
  defp unavailable(nil), do: Availability.no_source()
  defp unavailable(_reason), do: no_apps()

  defp no_apps do
    %{
      Availability.no_source()
      | status: :empty,
        note: %{de: "Für dich sind keine Apps freigegeben.", en: "No apps are available to you."}
    }
  end

  defp availability_for(ctx, data, range, presence \\ nil),
    do: build_availability(data.sources, data.covered, presence || data.presence, range, ctx)

  @doc false
  # Pure availability for a range (see `ReviewRelay.Sales.Availability`).
  def build_availability(sources, covered, presence, {from, to}, ctx) do
    latest = Filters.latest_report_day(ctx.today)
    horizon = Rollup.min_date(to, latest)
    synced = sources |> Enum.map(& &1.sales_synced_through) |> Enum.reject(&is_nil/1) |> Enum.max(Date, fn -> nil end)
    data_through = Rollup.max_date(synced, presence.sales_max_date)
    rows = presence.sales_rows
    lag = data_through && Date.diff(horizon, data_through)
    stale? = not is_nil(lag) and lag > 2

    missing =
      if data_through,
        do: from |> Rollup.days(Rollup.min_date(horizon, data_through)) |> Enum.reject(&MapSet.member?(covered, &1)),
        else: []

    flags = source_flags(sources)

    status =
      cond do
        sources == [] and rows == 0 -> :no_source
        rows == 0 and stale? -> :stale
        rows == 0 -> :empty
        stale? -> :stale
        missing != [] or flags.backfilling -> :partial
        true -> :ok
      end

    %{
      status: status,
      last_success_at:
        sources |> Enum.map(& &1.last_success_at) |> Enum.reject(&is_nil/1) |> Enum.max(DateTime, fn -> nil end),
      data_through: data_through,
      missing_days: Enum.take(missing, 62),
      note: availability_note(status, flags, data_through, missing),
      source_count: length(sources),
      measures: %{
        sales: rows > 0,
        analytics: presence.analytics_rows > 0,
        subscriptions: presence.subscription_rows > 0,
        finance: ctx.financial? and presence.finance_rows > 0
      }
    }
  end

  defp source_flags(sources) do
    now = DateTime.utc_now()

    %{
      backfilling: Enum.any?(sources, &(&1.status == "backfilling")),
      problem: Enum.any?(sources, &(&1.status in ["attention", "error"])),
      frozen: sources != [] and Enum.all?(sources, &(&1.status in ["paused", "disconnected"])),
      rate_limited: Enum.any?(sources, &(&1.rate_limited_until && DateTime.compare(&1.rate_limited_until, now) == :gt)),
      analytics_wanted: Enum.any?(sources, & &1.analytics_enabled),
      fresh: Enum.any?(sources, &(&1.status == "new"))
    }
  end

  defp availability_note(:no_source, _flags, _through, _missing), do: Availability.no_source().note

  defp availability_note(status, flags, through, missing) do
    cond do
      status == :stale ->
        text(
          "Die Daten reichen nur bis #{through} (Apple-Berichtstag, PT); neuere Berichte fehlen noch.",
          "Data is only available through #{through} (Apple report day, PT); newer reports are missing."
        )

      flags.backfilling ->
        text(
          "Die Historie wird noch importiert; ältere Werte können unvollständig sein.",
          "The history is still being imported; older figures may be incomplete."
        )

      flags.problem ->
        text(
          "Die Datenquelle meldet ein Problem – Details in den Einstellungen.",
          "The data source reports a problem – see the settings for details."
        )

      flags.rate_limited ->
        text(
          "Apple hat die Abrufrate begrenzt; der Import wird später fortgesetzt.",
          "Apple has rate limited requests; the import resumes later."
        )

      status == :partial ->
        text(
          "Für #{length(missing)} Tage im Zeitraum liegen keine importierten Berichte vor.",
          "#{length(missing)} days in the period have no imported reports."
        )

      status == :empty and flags.fresh ->
        text("Der erste Import steht noch aus.", "The first import is still pending.")

      status == :empty ->
        text("Für diesen Zeitraum liegen keine Verkaufsdaten vor.", "There are no sales rows for this period.")

      flags.frozen ->
        text(
          "Die Datenquelle ist pausiert oder getrennt; die Daten sind eingefroren.",
          "The data source is paused or disconnected; the data is frozen."
        )

      true ->
        nil
    end
  end

  defp text(de, en), do: %{de: de, en: en}

  # Availability of the Analytics measures (funnel): rows can be absent because Apple withholds small counts or
  # because the reports were not requested yet - never zero.
  defp analytics_availability(ctx, data, {from, to}) do
    presence = data.presence
    base = build_availability(data.sources, data.covered, presence, {from, to}, ctx)
    rows = presence.analytics_rows
    through = presence.analytics_max_date
    horizon = Rollup.min_date(to, Filters.latest_report_day(ctx.today))
    wanted? = Enum.any?(data.sources, & &1.analytics_enabled)

    {status, note} =
      cond do
        data.sources == [] and rows == 0 ->
          {:no_source, Availability.no_source().note}

        rows == 0 and not wanted? ->
          {:empty,
           text(
             "Analytics-Berichte sind nicht aktiviert oder noch nicht angefordert; Impressionen und Seitenaufrufe fehlen deshalb.",
             "Analytics reports are not enabled or not requested yet, so impressions and page views are missing."
           )}

        rows == 0 ->
          {:empty,
           text(
             "Noch keine Analytics-Daten im Zeitraum: Apple liefert erste Daten 24 bis 48 Stunden nach der Anforderung und lässt Zeilen mit weniger als 5 Nutzern weg.",
             "No analytics data in this period yet: Apple delivers first data 24 to 48 hours after the request and omits rows with fewer than 5 users."
           )}

        through && Date.diff(horizon, through) > 3 ->
          {:stale,
           text(
             "Die Analytics-Daten reichen nur bis #{through}.",
             "Analytics data is only available through #{through}."
           )}

        true ->
          {:ok,
           text(
             "Apple lässt Zeilen mit sehr wenigen Nutzern aus (Datenschutzschwelle); fehlende Zeilen sind nicht null.",
             "Apple omits rows with very few users (privacy threshold); absent rows are not zero."
           )}
      end

    %{base | status: status, note: note, data_through: through, missing_days: []}
  end

  defp subscription_availability(sources, presence) do
    rows = presence.subscription_rows
    enabled? = Enum.any?(sources, & &1.subscriptions_enabled)

    {status, note} =
      cond do
        sources == [] and rows == 0 ->
          {:no_source, Availability.no_source().note}

        rows == 0 and not enabled? ->
          {:empty, text("Abonnement-Berichte sind nicht aktiviert.", "Subscription reports are not enabled.")}

        rows == 0 ->
          {:empty, text("Keine Abonnement-Daten im Zeitraum.", "No subscription data in this period.")}

        true ->
          {:ok, nil}
      end

    simple_availability(sources, status, note, %{subscriptions: rows > 0})
  end

  defp finance_availability(sources, rows) do
    enabled? = Enum.any?(sources, & &1.finance_enabled)

    {status, note} =
      cond do
        sources == [] and rows == [] ->
          {:no_source, Availability.no_source().note}

        rows == [] and not enabled? ->
          {:empty, text("Finanzberichte sind nicht aktiviert.", "Finance reports are not enabled.")}

        rows == [] ->
          {:empty,
           text(
             "Apple veröffentlicht den Finanzbericht erst nach Ende des Geschäftsmonats (etwa am ersten Freitag danach).",
             "Apple publishes the finance report after the fiscal month has closed (about the first Friday after)."
           )}

        true ->
          {:ok, nil}
      end

    simple_availability(sources, status, note, %{finance: rows != []})
  end

  defp simple_availability(sources, status, note, measures) do
    %{
      status: status,
      last_success_at:
        sources |> Enum.map(& &1.last_success_at) |> Enum.reject(&is_nil/1) |> Enum.max(DateTime, fn -> nil end),
      data_through: nil,
      missing_days: [],
      note: note,
      source_count: length(sources),
      measures: Map.merge(%{sales: false, analytics: false, subscriptions: false, finance: false}, measures)
    }
  end

  # ------------------------------------------------------------------------------------------------ helpers

  @doc "The two conversion formulas the UI shows next to ratios (German and English)."
  @spec formulas() :: %{view_rate: text(), download_rate: text()}
  def formulas do
    %{
      view_rate: %{
        de: "Seitenaufrufe geteilt durch Impressionen (Zählungen aus den Analytics-Berichten)",
        en: "Product page views divided by impressions (counts from the Analytics reports)"
      },
      download_rate: %{
        de: "Erstdownloads geteilt durch Seitenaufrufe (Zählungen, nicht eindeutige Geräte)",
        en: "First-time downloads divided by product page views (counts, not unique devices)"
      }
    }
  end
end
