defmodule MetriOwl.Sales.Metrics do
  @moduledoc """
  Read model of the sales area: KPIs, series, breakdowns, funnel, subscriptions, payouts and the availability of the
  data. **Owner: intelligence agent (3). Consumer: UI agent (5), `Sales.Reports`, `Sales.Export`, `Sales.Insights`.**
  The shapes below are the contract with the UI. Every read function also takes an optional `opts` keyword list (`today:`,
  a `Date`, for tests); see `MetriOwl.Sales.Rollup` for the exact counting rules.

  ## Rules for every function

  * First argument is the actor (`%MetriOwl.Actor{}`), second the normalised filters (`MetriOwl.Sales.Filters`,
    use `normalize_filters/2`). Results are plain maps/lists, never Ash structs, never `Decimal`s outside `Money.t()`.
  * Restrict to `Sales.Access.scope(actor).app_ids` (and to `filters.app_ids` within that) in **every** query – the
    raw-SQL aggregations bypass Ash policies. `app_ids == []` returns empty results.
  * Money keys (`proceeds`, `revenue`, `refund_proceeds`, payouts, anything `Money.t()`) are **omitted** unless
    `Sales.Access.financial?(actor)`. Counts (downloads, units sold, transactions) are not financial.
  * Missing data is `nil` ("—"), never `0` (see `MetriOwl.Sales.Kpis`); `availability` explains why.
  * Currencies are never converted; `filters.currency` only restricts which currency's money is returned.
  * Dates are report days: Apple's are Pacific days, Google Play's order days are UTC days and its install statistics
    use the day of the report (UNVERIFIED which zone); nothing is shifted, so combined day axes can differ by a day.
  * **Two stores (App Store and Google Play).** `filters.store` (`nil` = both) restricts every read. Where the two stores
    define a measure differently, the numbers are **not** merged: Apple `downloads` and Google `installs` are different
    keys, proceeds exist for Apple only (Google: `nil`/absent, never `0`), impressions and page views are Apple only.
    What is sound to combine is combined: `units_sold`, `refund_units`, `transactions` (same definition in both stores)
    and the customer billing `revenue` per currency (amounts paid by customers, never converted). `by_store/3` and the
    `stores` key of `overview/3` show the per-store values next to every combined figure.
  * **Coverage of a combination.** A combined figure is only complete for days that **every active store** has
    imported (`covered_days/4` per store, the intersection in `data.covered`). Buckets with days outside it are
    `complete: false`, `Availability.stores` has the state of each store, and the change against the comparison period
    is computed over the days both stores cover (`overview.comparison`).
  * Sources: downloads/units/transactions/proceeds from `SalesDaily` (rebuilt from facts), impressions/page views from
    `SalesEngagement`, payouts from `SalesFinanceLine`, subscriptions from the two subscription resources. App rows
    without an app assignment (`app_id == nil`) are not part of any app figure.

  ## Shapes

  * `t:Filters.t/0` – the filters; `t:Kpis.t/0` / `t:Kpis.delta/0` – figures and change (see `MetriOwl.Sales.Kpis`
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

  alias MetriOwl.Actor
  alias MetriOwl.Insights.SQL
  alias MetriOwl.Sales.{Access, AlertText, Availability, Filters, Kpis, Money, Query, Rollup, Stats}
  alias MetriOwl.Sales.Google.Errors, as: GoogleErrors

  @stores ~w(apple google_play)

  @type text :: %{de: String.t(), en: String.t()}
  @type app_ref :: %{
          id: String.t(),
          name: String.t(),
          apple_id: String.t() | nil,
          bundle_id: String.t() | nil,
          google_package_name: String.t() | nil
        }

  @type store :: String.t()

  @type bucket :: %{
          required(Kpis.count_key()) => non_neg_integer() | nil,
          optional(Kpis.money_key()) => Money.t() | nil,
          required(:date) => Date.t(),
          required(:period_end) => Date.t(),
          required(:days) => pos_integer(),
          required(:partial) => boolean(),
          required(:complete) => boolean()
        }

  @typedoc """
  The figures of one store inside an overview: its own KPIs, comparison and availability. `present?` is false for a
  store without any source or data (never shown as zero).
  """
  @type store_overview :: %{
          store: store(),
          kpis: %{current: Kpis.t(), previous: Kpis.t() | nil, delta: Kpis.delta() | nil},
          availability: Availability.t()
        }

  @typedoc """
  How the change against the comparison period was computed: `through` is the last day that every active store has
  imported when that is before the end of the range (the change then covers `from..through` and the same number of
  days of the comparison period), `nil` otherwise.
  """
  @type comparison :: %{through: Date.t() | nil, stores: [store()]}

  @type overview :: %{
          filters: Filters.t(),
          financial?: boolean(),
          kpis: %{current: Kpis.t(), previous: Kpis.t() | nil, delta: Kpis.delta() | nil},
          stores: [store_overview()],
          comparison: comparison(),
          previous_range: {Date.t(), Date.t()} | nil,
          series: [bucket()],
          previous_series: [bucket()],
          currencies: [String.t()],
          availability: Availability.t()
        }

  @typedoc """
  One store in `by_store/3`. `kpis` are the store's own figures (Apple: `downloads`..., Google: `installs`...),
  `sales` the purchase counts, `customer_billing` the money customers paid per currency (financial actors only),
  `proceeds` Apple only (`nil` for Google: not reported), `earnings` Google only (financial actors only):
  the earnings-report lines of the period by transaction type and merchant currency, **not netted** (the sign
  convention of fee and tax lines is not verified).
  """
  @type store_row :: %{
          required(:store) => store(),
          required(:present?) => boolean(),
          required(:kpis) => Kpis.t(),
          required(:previous) => Kpis.t() | nil,
          required(:delta) => Kpis.delta() | nil,
          required(:sales) => %{
            paid_app_units: integer() | nil,
            iap_units: integer() | nil,
            subscription_units: integer() | nil,
            subscriptions_new: integer() | nil,
            subscriptions_renew: integer() | nil,
            units_sold: integer() | nil,
            refund_units: integer() | nil,
            transactions: integer() | nil
          },
          optional(:customer_billing) => Money.t() | nil,
          optional(:proceeds) => Money.t() | nil,
          optional(:earnings) => %{String.t() => %{String.t() => Decimal.t()}} | nil,
          required(:availability) => Availability.t()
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
          stores: [store()],
          platforms: [String.t()],
          kpis: Kpis.t(),
          delta: Kpis.delta() | nil,
          by_store: %{store() => Kpis.t()},
          sparkline_metric: :downloads | :installs,
          sparkline: [non_neg_integer() | nil],
          sparklines: %{store() => [non_neg_integer() | nil]},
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
  Google Play install statistics (`overview` rows; the `country` rows only feed `by_country`, never the totals).
  `impressions` and `page_views` are always `nil` (not reported by these files); `active_devices` is the snapshot of
  the newest day (`count` is `nil` when the apps' newest snapshots are from different days).
  """
  @type google_funnel :: %{
          installs: non_neg_integer() | nil,
          uninstalls: non_neg_integer() | nil,
          device_installs: non_neg_integer() | nil,
          device_uninstalls: non_neg_integer() | nil,
          device_updates: non_neg_integer() | nil,
          previous: map() | nil,
          delta: map() | nil,
          impressions: nil,
          page_views: nil,
          active_devices: %{count: non_neg_integer() | nil, as_of: Date.t(), snapshot_dates: [Date.t()]} | nil,
          series: [map()],
          by_country: [map()],
          availability: Availability.t(),
          note: text()
        }

  @typedoc """
  Funnel from **Analytics reports only** (impressions, page views and the downloads of the same report), so that the
  ratios are internally consistent; the totals can differ from `overview.kpis.downloads` (Sales reports) and the UI
  says so. `downloads = first_downloads + redownloads`.
  """
  @type funnel :: %{
          filters: Filters.t(),
          stores: [store()],
          google: google_funnel() | nil,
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

  @typedoc """
  One calendar month of the Google Play earnings report. `currencies` has one entry per merchant currency with the
  lines by transaction type (`amount` = sum with the sign of the report; `lines` = number of lines). There is no net
  amount: the sign convention of fee and tax lines is not verified. `charges` / `charge_refunds` are the sums of the
  `Charge` / `Charge refund` lines (`nil` when there are none).
  """
  @type google_payout_month :: %{
          month: String.t(),
          report_available: boolean(),
          lines: non_neg_integer(),
          currencies: [
            %{
              currency: String.t(),
              types: [%{type: String.t(), lines: non_neg_integer(), amount: Decimal.t()}],
              lines: non_neg_integer(),
              charges: Decimal.t() | nil,
              charge_refunds: Decimal.t() | nil
            }
          ]
        }

  @type payouts :: %{
          months: [payout_month()],
          availability: Availability.t(),
          note: text(),
          google: %{months: [google_payout_month()], availability: Availability.t(), note: text()}
        }

  # ------------------------------------------------------------------------------------------------ filters

  @doc "See `MetriOwl.Sales.Filters.normalize_filters/2`."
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
      {delta, comparison} = comparison(data, filters, range, prev_range, current, previous, ctx.financial?)

      %{
        filters: filters,
        financial?: ctx.financial?,
        kpis: %{current: current.kpis, previous: previous && previous.kpis, delta: delta},
        stores: store_overviews(ctx, data, filters, range, prev_range),
        comparison: comparison,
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

  # The change against the comparison period. With complete coverage it is the plain KPI delta. Otherwise it is
  # computed over the days every active store has imported (for a single store: its own imported days), so that a
  # store that lags behind - or the newest day whose report is not out yet - does not make the newest days look like a
  # collapse (`comparison.through` names the last common day).
  defp comparison(data, filters, range, prev_range, current, previous, financial?) do
    {delta, through} = covered_delta(data, filters, range, prev_range, current, previous, financial?)
    {delta, %{through: through, stores: data.stores}}
  end

  @doc false
  # `{delta, through}`: the KPI change against `prev_range`, limited to the covered days when the newest days of
  # `range` are not imported yet (`through` = last covered day, `nil` when the whole range is covered).
  def covered_delta(data, filters, {from, to} = range, prev_range, current, previous, financial?) do
    through = common_through(data, range)

    cond do
      is_nil(prev_range) or is_nil(through) or Date.compare(through, to) != :lt ->
        comparable? = previous && not Rollup.empty_kpis?(previous.kpis)
        {if(comparable?, do: Kpis.delta(current.kpis, previous.kpis)), nil}

      Date.compare(through, from) == :lt ->
        {nil, through}

      true ->
        days = Date.diff(through, from) + 1
        {pfrom, _pto} = prev_range
        cur = period(data, filters, {from, through}, financial?)
        prev = period(data, filters, {pfrom, Date.add(pfrom, days - 1)}, financial?)
        delta = if(Rollup.empty_kpis?(prev.kpis), do: nil, else: Kpis.delta(cur.kpis, prev.kpis))
        {delta, through}
    end
  end

  # The newest day of `range` that every coverage store has imported, `nil` when a store has none in the range.
  defp common_through(%{stores: stores} = data, {from, to}) when stores != [] do
    lasts =
      Enum.map(stores, fn store ->
        data.covered_by_store
        |> Map.get(store, MapSet.new())
        |> Enum.filter(&in_range?(&1, from, to))
        |> Enum.max(Date, fn -> nil end)
      end)

    if Enum.any?(lasts, &is_nil/1), do: nil, else: Enum.min(lasts, Date)
  end

  defp common_through(_data, _range), do: nil

  # Per-store KPIs and availability next to the combined figures.
  defp store_overviews(ctx, data, filters, range, prev_range) do
    for store <- data.source_stores do
      store_data = restrict(data, store)
      current = period(store_data, filters, range, ctx.financial?)
      previous = prev_range && period(store_data, filters, prev_range, ctx.financial?)
      {delta, _through} = covered_delta(store_data, filters, range, prev_range, current, previous, ctx.financial?)

      %{
        store: store,
        kpis: %{
          current: current.kpis,
          previous: previous && previous.kpis,
          delta: delta
        },
        availability: availability_for(ctx, store_data, range)
      }
    end
  end

  defp empty_overview(actor, filters, availability) do
    financial? = Access.financial?(actor)

    %{
      filters: filters,
      financial?: financial?,
      kpis: %{current: Kpis.empty(financial?), previous: nil, delta: nil},
      stores: [],
      comparison: %{through: nil, stores: []},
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
           Query.engagement_by_country(ctx, q, filters.from, filters.to) ++
             Query.google_engagement_by_country(ctx, q, filters.from, filters.to)}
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

  # Groups rows by `dim`, adds KPIs, the stores the row comes from and the share of (Apple) downloads, sorts and limits.
  defp breakdown(rows, ctx, filters, eng_by_dim) do
    accs = rows |> Enum.group_by(& &1.dim) |> Map.new(fn {dim, list} -> {dim, Rollup.from_rows(list)} end)
    total = accs |> Map.values() |> Enum.map(&(&1.first + &1.re)) |> Enum.sum()

    accs
    |> Enum.map(fn {dim, acc} ->
      kpis = Rollup.kpis(acc, Map.get(eng_by_dim, dim), ctx.financial?, filters.currency)

      {dim,
       kpis
       |> Map.put(:share_of_downloads, Stats.ratio(kpis.downloads, total))
       |> Map.put(:stores, acc_stores(acc))}
    end)
    |> Enum.sort_by(fn {dim, row} -> sort_key(row, dim) end)
    |> Enum.take(250)
  end

  defp acc_stores(acc) do
    Enum.filter(@stores, fn
      "apple" -> acc.apple_rows > 0
      "google_play" -> acc.google_rows > 0
    end)
  end

  defp sort_key(row, name) do
    {-(row.downloads || -1), -(row.installs || -1), -(row.units_sold || -1), name}
  end

  @doc "Breakdown by product (app, in-app purchase, subscription), at most 250 rows."
  @spec by_product(Actor.t(), Filters.t(), keyword()) :: [product_row()]
  def by_product(actor, filters, opts \\ []) do
    with %{} = ctx <- Query.ctx(actor, opts), %{} = q <- Query.params(ctx, filters) do
      {rows, products, eng} =
        Query.run(ctx, fn ->
          {Query.product_rows(ctx, q, filters.from, filters.to), Query.products(ctx),
           Query.engagement_rows(ctx, q, filters.from, filters.to) ++
             Query.google_engagement_rows(ctx, q, filters.from, filters.to)}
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
        store = list |> Enum.map(&Map.get(&1, :store)) |> Enum.find("apple", & &1)
        eng = if kind == "app", do: Map.get(eng_by_app, {app_id, store})
        kpis = Rollup.kpis(acc, eng, ctx.financial?, filters.currency)

        Map.merge(kpis, %{
          store: store,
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

  defp app_ref(app) do
    %{
      id: app.id,
      name: app.name,
      apple_id: app.apple_id,
      bundle_id: app.bundle_id,
      google_package_name: Map.get(app, :google_package_name)
    }
  end

  # Engagement per app and store (Apple measures and Google install statistics never share a key).
  defp eng_per_app(eng_rows) do
    eng_rows
    |> Enum.group_by(&{&1.app_id, &1.store})
    |> Map.new(fn {key, list} -> {key, Enum.reduce(list, nil, &Rollup.add_eng(&2, &1.measure, &1.count))} end)
  end

  @doc """
  One entry per accessible app (also apps without data: their KPIs are `nil`, `availability` says why). `stores` lists
  the stores the app is known in (an Apple ID, a Google package name or imported data), `by_store` has the KPIs of each
  of them (so the UI shows the split next to the combined figure), `sparklines` one series per store (Apple:
  downloads, Google Play: installs; they are different measures and are drawn as two lines, not added up) and
  `sparkline` the first of them. `platforms` lists the platforms the app is known on (`Query.app_platforms/2`).

  `filters.activity` drops apps without activity in the period: `"active"` keeps apps with a download, install, unit
  sold, transaction or money amount, `"revenue"` apps with a money amount (financial actors only; for everybody else
  it acts like `"active"`).
  """
  @spec apps_overview(Actor.t(), Filters.t(), keyword()) :: [apps_overview_row()]
  def apps_overview(actor, filters, opts \\ []) do
    with %{} = ctx <- Query.ctx(actor, opts), %{} = q <- Query.params(ctx, filters) do
      prev_range = Filters.compare_range(filters)
      range = {filters.from, filters.to}
      data = load(ctx, q, range, prev_range)
      {apps, platforms} = Query.run(ctx, fn -> {Query.apps(ctx, q.apps), Query.app_platforms(ctx, q.apps)} end)
      buckets = Filters.buckets(filters.from, filters.to, filters.granularity)
      rows_by_app = Enum.group_by(data.sales_rows, & &1.app_id)
      eng_by_app = Enum.group_by(data.eng_rows, & &1.app_id)

      Enum.map(apps, fn app ->
        app_data =
          data
          |> Map.put(:sales_rows, Map.get(rows_by_app, app.id, []))
          |> Map.put(:eng_rows, Map.get(eng_by_app, app.id, []))
          |> index()

        app_stores = app_stores(app, app_data, filters.store)
        current = period(app_data, filters, range, ctx.financial?)
        previous = prev_range && period(app_data, filters, prev_range, ctx.financial?)
        coverage = Map.update!(app_data, :stores, fn stores -> Enum.filter(stores, &(&1 in app_stores)) end)
        {delta, _through} = covered_delta(coverage, filters, range, prev_range, current, previous, ctx.financial?)
        sparklines = Map.new(app_stores, &{&1, store_sparkline(app_data, &1, buckets)})

        %{
          app: app_ref(app),
          stores: app_stores,
          platforms: Map.get(platforms, app.id, []),
          kpis: current.kpis,
          delta: delta,
          by_store:
            Map.new(app_stores, fn store ->
              store_data = restrict(app_data, store)
              {store, period(store_data, filters, range, ctx.financial?).kpis}
            end),
          sparkline_metric: sparkline_metric(app_stores),
          sparkline: sparklines |> Map.get(List.first(app_stores)) |> Kernel.||([]),
          sparklines: sparklines,
          availability: availability_for(ctx, app_data, range, app_presence(app_data, range, data.presence))
        }
      end)
      |> filter_activity(Map.get(filters, :activity), ctx.financial?)
    else
      _ -> []
    end
  end

  @activity_counts ~w(downloads installs units_sold transactions updates)a
  @activity_money ~w(revenue proceeds)a

  @doc "Keeps the app rows with activity (`nil`: all rows; see `apps_overview/3`)."
  @spec filter_activity([map()], String.t() | nil, boolean()) :: [map()]
  def filter_activity(rows, nil, _financial?), do: rows
  def filter_activity(rows, "revenue", true), do: Enum.filter(rows, &money_activity?(&1.kpis))
  def filter_activity(rows, _activity, _financial?), do: Enum.filter(rows, &active?(&1.kpis))

  defp active?(kpis) do
    Enum.any?(@activity_counts, fn key -> (Map.get(kpis, key) || 0) != 0 end) or money_activity?(kpis)
  end

  defp money_activity?(kpis) do
    Enum.any?(@activity_money, fn key ->
      kpis |> Map.get(key) |> Kernel.||(%{}) |> Enum.any?(fn {_currency, amount} -> not Decimal.eq?(amount, 0) end)
    end)
  end

  # The stores an app belongs to: mapped (Apple ID / package name), with imported data, or both; limited by the filter.
  defp app_stores(app, app_data, store_filter) do
    with_rows = app_data.sales_rows |> Enum.map(& &1.store) |> Enum.uniq()
    with_eng = app_data.eng_rows |> Enum.map(& &1.store) |> Enum.uniq()

    mapped =
      [
        (app.apple_id not in [nil, ""] && "apple") || nil,
        (app.google_package_name not in [nil, ""] && "google_play") || nil
      ]

    Enum.filter(@stores, fn store ->
      (store in with_rows or store in with_eng or store in mapped) and (is_nil(store_filter) or store == store_filter)
    end)
  end

  defp sparkline_metric(["google_play"]), do: :installs
  defp sparkline_metric(_), do: :downloads

  defp store_sparkline(app_data, store, buckets) do
    store_data = restrict(app_data, store)
    has_rows? = rows_in?(store_data, store_data.range)
    Enum.map(buckets, &bucket_value(store_data, &1, has_rows?, store))
  end

  # Apple: downloads of the bucket; Google Play: user installs of the bucket (install statistics).
  defp bucket_value(data, bucket, has_rows?, "apple") do
    dates = Rollup.days(bucket.date, bucket.period_end)
    covered? = Enum.any?(dates, &MapSet.member?(data.covered, &1))
    acc = Rollup.merge_all(Enum.map(dates, &Map.get(data.sales_by_day, &1)))

    cond do
      not has_rows? or not covered? -> nil
      acc -> acc.first + acc.re
      true -> 0
    end
  end

  defp bucket_value(data, bucket, _has_rows?, "google_play") do
    dates = Rollup.days(bucket.date, bucket.period_end)

    case dates |> Enum.map(&Map.get(data.eng_by_day, &1)) |> Rollup.merge_eng() do
      nil -> nil
      eng -> Map.get(eng, :install_user)
    end
  end

  defp app_presence(data, {from, to}, global) do
    rows = Enum.filter(data.sales_rows, &in_range?(&1.date, from, to))
    eng = Enum.filter(data.eng_rows, &(&1.store == "apple" and in_range?(&1.date, from, to)))
    inst = Enum.filter(data.eng_rows, &(&1.store == "google_play" and in_range?(&1.date, from, to)))

    %{
      global
      | sales_rows: length(rows),
        sales_max_date: rows |> Enum.map(& &1.date) |> Enum.max(Date, fn -> nil end),
        analytics_rows: length(eng),
        analytics_max_date: eng |> Enum.map(& &1.date) |> Enum.max(Date, fn -> nil end)
    }
    |> Map.merge(%{
      install_rows: length(inst),
      install_max_date: inst |> Enum.map(& &1.date) |> Enum.max(Date, fn -> nil end)
    })
  end

  @doc """
  Impressions to page views to downloads from the Apple Analytics reports (see `t:funnel/0`) and, next to it, the
  Google Play install statistics (`google`, see `t:google_funnel/0`). The two are different reports with different
  definitions and are never added: Google reports no impressions or product page views here (`nil`), Apple reports no
  installs or uninstalls.
  """
  @spec funnel(Actor.t(), Filters.t(), keyword()) :: funnel()
  def funnel(actor, filters, opts \\ []) do
    with %{} = ctx <- Query.ctx(actor, opts), %{} = q <- Query.params(ctx, filters) do
      prev_range = Filters.compare_range(filters)
      range = {filters.from, filters.to}
      data = load(ctx, q, range, prev_range)

      {by_country, g_by_country, active} =
        Query.run(ctx, fn ->
          {Query.engagement_by_country(ctx, q, filters.from, filters.to),
           Query.google_engagement_by_country(ctx, q, filters.from, filters.to),
           Query.google_active_devices(ctx, q, filters.from, filters.to)}
        end)

      apple = restrict(data, "apple")
      current_eng = period_eng(apple, range)
      previous_eng = prev_range && period_eng(apple, prev_range)
      previous = previous_eng && Rollup.rates(previous_eng)
      google? = "google_play" in data.source_stores

      %{
        filters: filters,
        stores: data.source_stores,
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
        series: funnel_series(apple, filters),
        by_country: funnel_countries(by_country),
        google: if(google?, do: google_funnel(ctx, data, filters, range, prev_range, g_by_country, active)),
        availability:
          if(filters.store == "google_play" or data.source_stores == ["google_play"],
            do: install_availability(ctx, restrict(data, "google_play"), range),
            else: analytics_availability(ctx, apple, range)
          )
      }
    else
      reason -> empty_funnel(filters, unavailable(reason))
    end
  end

  defp empty_funnel(filters, availability) do
    %{
      filters: filters,
      stores: [],
      impressions: nil,
      page_views: nil,
      first_downloads: nil,
      redownloads: nil,
      downloads: nil,
      conversion: %{view_rate: nil, download_rate: nil, formulas: formulas(), previous: nil, note: nil},
      series: [],
      by_country: [],
      google: nil,
      availability: availability
    }
  end

  @google_keys ~w(installs uninstalls device_installs device_uninstalls device_updates)a

  defp google_funnel(ctx, data, filters, range, prev_range, by_country, active) do
    g = restrict(data, "google_play")
    current = period_eng(g, range)
    previous = prev_range && period_eng(g, prev_range)
    kpis = Rollup.kpis(nil, current, false)
    prev_kpis = previous && Rollup.kpis(nil, previous, false)

    %{
      installs: kpis.installs,
      uninstalls: kpis.uninstalls,
      device_installs: kpis.device_installs,
      device_uninstalls: kpis.device_uninstalls,
      device_updates: kpis.device_updates,
      previous: prev_kpis && Map.take(prev_kpis, @google_keys),
      delta: if(prev_kpis && current && previous, do: Map.take(Kpis.delta(kpis, prev_kpis), @google_keys)),
      impressions: nil,
      page_views: nil,
      active_devices: active_devices(active),
      series: google_series(g, filters),
      by_country: google_countries(by_country),
      availability: install_availability(ctx, g, range),
      note: google_funnel_note()
    }
  end

  # The snapshot values of apps can only be added up when they are from the same day (the state of that day).
  defp active_devices([]), do: nil

  defp active_devices(rows) do
    dates = rows |> Enum.map(& &1.date) |> Enum.uniq()

    case dates do
      [date] -> %{count: rows |> Enum.map(& &1.count) |> Enum.sum(), as_of: date, snapshot_dates: dates}
      _ -> %{count: nil, as_of: Enum.max(dates, Date), snapshot_dates: Enum.sort(dates, Date)}
    end
  end

  defp google_series(g, filters) do
    filters.from
    |> Filters.buckets(filters.to, filters.granularity)
    |> Enum.map(fn bucket ->
      dates = Rollup.days(bucket.date, bucket.period_end)
      eng = dates |> Enum.map(&Map.get(g.eng_by_day, &1)) |> Rollup.merge_eng()
      with_days = Enum.count(dates, &Map.has_key?(g.eng_by_day, &1))
      kpis = Rollup.kpis(nil, eng, false)

      bucket
      |> Map.put(:complete, with_days == bucket.days)
      |> Map.merge(Map.take(kpis, @google_keys))
    end)
  end

  defp google_countries(rows) do
    rows
    |> Enum.group_by(& &1.country)
    |> Enum.map(fn {country, list} ->
      eng = Enum.reduce(list, nil, &Rollup.add_eng(&2, &1.measure, &1.count))
      Map.put(Map.take(Rollup.kpis(nil, eng, false), @google_keys), :country, country)
    end)
    |> Enum.sort_by(&{-(&1.installs || 0), &1.country})
    |> Enum.take(250)
  end

  defp google_funnel_note do
    text(
      "Google nennt tägliche Nutzer-Installationen (Nutzer, die die App auf mindestens einem Gerät installiert haben) und Geräte-Installationen. Impressionen, Seitenaufrufe und Konversion der Store-Seite liefern diese Berichte nicht; Installationen sind nicht Apples Downloads. „Aktive Geräte“ sind eine Momentaufnahme und werden nicht über Tage addiert. Länderzeilen sind dieselben Installationen nach Land.",
      "Google reports daily user installs (users who installed the app on at least one device that day) and device installs. These reports contain no impressions, product page views or store-listing conversion; installs are not Apple's downloads. Active devices are a snapshot of one day and are never added over days. Country rows are the same installs by country."
    )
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
        availability: subscription_availability(Enum.filter(sources, &(&1.store == "apple")), presence)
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
  The stores that have a sales source in the workspace (`"apple"`, `"google_play"`, in that order), for the store
  filter of the pages. `[]` without a source or tenant. Readable by every signed-in user (store names only).
  """
  @spec stores(Actor.t(), keyword()) :: [store()]
  def stores(actor, opts \\ []) do
    case Query.ctx(actor, opts) do
      nil ->
        []

      ctx ->
        present = ctx |> Query.run(fn -> Query.sources(ctx) end) |> Enum.map(& &1.store)
        Enum.filter(@stores, &(&1 in present))
    end
  end

  @doc """
  The two stores side by side: one entry per store in the filter's scope that has a source or data (`[]` without any),
  App Store first. Nothing is merged: Apple's `downloads` and Google's `installs` sit in their own `kpis`, proceeds
  exist for Apple only, the Google earnings lines are listed by transaction type and are not netted.

  `sales` holds the purchase counts of the period: `paid_app_units`, `iap_units`, `subscription_units` and the split of
  subscriptions into `subscriptions_new` / `subscriptions_renew` (facts: Apple's `Subscription` column, the Google order
  number suffix), `units_sold`, `refund_units`, `transactions` - `nil` when the store has no sales rows in the period.
  Money keys (`customer_billing`, `proceeds`, `earnings`) exist for financial actors only.
  """
  @spec by_store(Actor.t(), Filters.t(), keyword()) :: [store_row()]
  def by_store(actor, filters, opts \\ []) do
    with %{} = ctx <- Query.ctx(actor, opts), %{} = q <- Query.params(ctx, filters) do
      prev_range = Filters.compare_range(filters)
      range = {filters.from, filters.to}
      data = load(ctx, q, range, prev_range)

      {split, earnings} =
        Query.run(ctx, fn ->
          {Query.subscription_split(ctx, q, filters.from, filters.to),
           if(ctx.financial? and ctx.app_ids == :all and "google_play" in data.source_stores,
             do: Query.google_finance_by_type(ctx, q.apps, filters.from, filters.to),
             else: []
           )}
        end)

      for store <- data.source_stores do
        store_data = restrict(data, store)
        current = period(store_data, filters, range, ctx.financial?)
        previous = prev_range && period(store_data, filters, prev_range, ctx.financial?)
        {delta, _through} = covered_delta(store_data, filters, range, prev_range, current, previous, ctx.financial?)
        acc = period_acc(store_data, range)

        row = %{
          store: store,
          present?: store_data.sources != [] or store_data.sales_rows != [],
          kpis: current.kpis,
          previous: previous && previous.kpis,
          delta: delta,
          sales: store_sales(acc, Enum.filter(split, &(&1.store == store))),
          availability: availability_for(ctx, store_data, range)
        }

        if ctx.financial?, do: Map.merge(row, store_money(store, current.kpis, earnings, filters.currency)), else: row
      end
    else
      _ -> []
    end
  end

  defp period_acc(data, {from, to}) do
    data.sales_by_day
    |> Enum.filter(fn {date, _} -> in_range?(date, from, to) end)
    |> Enum.map(&elem(&1, 1))
    |> Rollup.merge_all()
  end

  defp store_sales(nil, _split) do
    %{
      paid_app_units: nil,
      iap_units: nil,
      subscription_units: nil,
      subscriptions_new: nil,
      subscriptions_renew: nil,
      units_sold: nil,
      refund_units: nil,
      transactions: nil
    }
  end

  defp store_sales(acc, split) do
    kind_units = fn kind ->
      split |> Enum.filter(&(&1.subscription_kind == kind)) |> Enum.map(& &1.units) |> Enum.sum()
    end

    %{
      paid_app_units: acc.paid_app_units,
      iap_units: acc.iap_units,
      subscription_units: acc.subscription_units,
      subscriptions_new: if(split == [], do: nil, else: kind_units.("new")),
      subscriptions_renew: if(split == [], do: nil, else: kind_units.("renew")),
      units_sold: acc.sold,
      refund_units: acc.refund_units,
      transactions: acc.tx
    }
  end

  # Money of a store row: customer billing for both stores, proceeds for Apple (Google: unknown), Google earnings lines.
  defp store_money("apple", kpis, _earnings, _currency),
    do: %{customer_billing: kpis.revenue, proceeds: kpis.proceeds, earnings: nil}

  defp store_money("google_play", kpis, earnings, currency) do
    by_currency =
      earnings
      |> Enum.reject(&(not is_nil(currency) and &1.currency != currency))
      |> Enum.group_by(& &1.currency)
      |> Map.new(fn {code, list} -> {code, Map.new(list, &{&1.transaction_type, &1.earnings})} end)

    %{customer_billing: kpis.revenue, proceeds: nil, earnings: if(by_currency == %{}, do: nil, else: by_currency)}
  end

  @doc """
  Earnings per month – **financial actors only**: everybody else (and `app_ids` outside the scope; finance data needs
  `app_ids == :all`) gets `{:error, :forbidden}`. The months overlapping `filters.from..to` are returned, newest first.

  * `months` - Apple Finance reports per **fiscal month** (Apple's fiscal calendar differs from the calendar months).
  * `google.months` - Google Play earnings-report lines per **calendar month** (UTC transaction date) and merchant
    currency, by transaction type exactly as reported (*Charge*, *Charge refund*, *Google fee*, *Tax* ...). **They are
    not netted**: the sign convention of fee and tax lines is UNVERIFIED, so no net amount is computed. The two
    sections never share a month list or a total.

  With `filters.store == "google_play"` the Apple months are not read (empty), with `"apple"` the Google section is
  empty.
  """
  @spec payouts(Actor.t(), Filters.t(), keyword()) :: {:ok, payouts()} | {:error, :forbidden}
  def payouts(actor, filters, opts \\ []) do
    with true <- Access.financial?(actor),
         %{app_ids: :all} = ctx <- Query.ctx(actor, opts) do
      months = filters.from |> month_keys(filters.to) |> Enum.reverse()
      apps = filters.app_ids
      store = Map.get(filters, :store)
      apple? = store != "google_play"
      google? = store != "apple"

      {rows, g_rows, sources} =
        Query.run(ctx, fn ->
          {if(apple?, do: Query.finance_rows(ctx, apps, List.last(months), hd(months)), else: []),
           if(google?, do: Query.google_finance_rows(ctx, apps, List.last(months), hd(months)), else: []),
           Query.sources(ctx)}
        end)

      app_refs = apps_by_id(ctx, rows |> Enum.map(& &1.app_id) |> Enum.reject(&is_nil/1) |> Enum.uniq())
      by_month = Enum.group_by(rows, & &1.fiscal_month)
      g_by_month = Enum.group_by(g_rows, & &1.fiscal_month)
      apple_sources = Enum.filter(sources, &(&1.store == "apple"))
      google_sources = Enum.filter(sources, &(&1.store == "google_play"))

      {:ok,
       %{
         months: Enum.map(months, &payout_month(&1, Map.get(by_month, &1, []), app_refs, filters.currency)),
         availability: finance_availability(apple_sources, rows),
         note: payout_note(),
         google: %{
           months: Enum.map(months, &google_payout_month(&1, Map.get(g_by_month, &1, []), filters.currency)),
           availability: finance_availability(google_sources, g_rows, "google_play"),
           note: google_payout_note()
         }
       }}
    else
      _ -> {:error, :forbidden}
    end
  end

  defp google_payout_note do
    %{
      de:
        "Zeilen je Kalendermonat (UTC) und Händlerwährung, nach Transaktionsart wie im Bericht (Vorzeichen wie im Bericht). Es wird kein Nettobetrag berechnet, weil die Vorzeichenregel der Gebühren- und Steuerzeilen nicht geprüft ist. Das sind keine Banküberweisungen und nicht Apples Geschäftsmonate.",
      en:
        "Lines per calendar month (UTC) and merchant currency, by transaction type as reported (signs as in the report). No net amount is computed because the sign convention of fee and tax lines is not verified. These are not bank transfers and not Apple's fiscal months."
    }
  end

  # Types in the order a reader expects them; unknown types follow alphabetically.
  defp type_rank(type) do
    case String.downcase(type) do
      "charge" -> 0
      "charge refund" -> 1
      "google fee" -> 2
      "google fee refund" -> 3
      "tax" -> 4
      "tax refund" -> 5
      _ -> 9
    end
  end

  defp google_payout_month(month, [], _currency) do
    %{month: month, report_available: false, lines: 0, currencies: []}
  end

  defp google_payout_month(month, rows, currency) do
    currencies =
      rows
      |> Enum.reject(&(not is_nil(currency) and &1.currency != currency))
      |> Enum.group_by(& &1.currency)
      |> Enum.map(fn {code, list} ->
        types =
          list
          |> Enum.group_by(& &1.transaction_type)
          |> Enum.map(fn {type, items} ->
            %{
              type: type,
              lines: items |> Enum.map(& &1.lines) |> Enum.sum(),
              amount: items |> Enum.map(& &1.earnings) |> Enum.reduce(Decimal.new(0), &Decimal.add/2)
            }
          end)
          |> Enum.sort_by(&{type_rank(&1.type), &1.type})

        charges = Enum.find(types, &(String.downcase(&1.type) == "charge"))
        refunds = Enum.find(types, &(String.downcase(&1.type) == "charge refund"))

        %{
          currency: code,
          types: types,
          lines: types |> Enum.map(& &1.lines) |> Enum.sum(),
          charges: charges && charges.amount,
          charge_refunds: refunds && refunds.amount
        }
      end)
      |> Enum.sort_by(& &1.currency)

    %{month: month, report_available: true, lines: rows |> Enum.map(& &1.lines) |> Enum.sum(), currencies: currencies}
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
        |> Enum.group_by(&{&1.app_id, &1.product})
        |> Enum.map(fn {{app_id, _product}, list} ->
          app = Map.get(app_refs, app_id)

          %{
            app: app,
            # The lines of an app are summed over its products: the report title of one of them would be misleading.
            title: (app && app.name) || Enum.find_value(list, & &1.title),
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
  "stale", "connect a source"). See `MetriOwl.Sales.Availability`.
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
  #
  # Keys of the result: `sales_rows`/`eng_rows` (every row carries its `store`), `sources` (in the store scope of `q`),
  # `source_stores` (stores that have a source or rows), `covered_by_store` (imported days per store), `stores` (the
  # stores that take part in a combination: they have rows or have imported something) and `covered`, the days every
  # one of those stores has imported - the only days on which a combined figure is complete. `presence_by_store` holds
  # the presence counts of each store, `presence` those of the whole scope.
  def load(ctx, q, {rfrom, rto} = range, prev_range) do
    {from, to} = union_range(range, prev_range)

    {sales_rows, apple_eng, google_eng, all_sources, row_days, import_days, google_months, presence, presence_by_store,
     mapped_apps} =
      Query.run(ctx, fn ->
        sources = Query.sources(ctx)
        row_days = Query.sales_row_days(ctx, from, to)
        scoped = if q.store, do: [q.store], else: @stores

        in_scope =
          Enum.filter(
            @stores,
            &(&1 in scoped and (&1 in Enum.map(sources, fn x -> x.store end) or Map.has_key?(row_days, &1)))
          )

        presence = Query.presence(ctx, q, rfrom, rto)

        by_store =
          case in_scope do
            [only] -> %{only => presence}
            stores -> Map.new(stores, &{&1, Query.presence(ctx, %{q | store: &1}, rfrom, rto)})
          end

        {Query.sales_rows(ctx, q, from, to), Query.engagement_rows(ctx, q, from, to),
         Query.google_engagement_rows(ctx, q, from, to), sources, row_days, Query.import_days(ctx, from, to),
         Query.google_sales_months(ctx, from, to), presence, by_store,
         if(q.apps, do: Query.apps(ctx, q.apps), else: [])}
      end)

    scoped = if q.store, do: [q.store], else: @stores
    sources = Enum.filter(all_sources, &(&1.store in scoped))

    source_stores =
      Enum.filter(
        @stores,
        &(&1 in scoped and (&1 in Enum.map(sources, fn x -> x.store end) or Map.has_key?(row_days, &1)))
      )

    # With an app selection only the stores the apps belong to count: mapped (Apple ID / package name) or with data.
    source_stores = scope_to_apps(source_stores, q.apps, mapped_apps, sales_rows, apple_eng ++ google_eng)

    covered_by_store =
      Map.new(source_stores, fn store ->
        known = Map.get(row_days, store, MapSet.new())
        known = if store == "apple", do: MapSet.union(known, import_days), else: known
        store_sources = Enum.filter(sources, &(&1.store == store))
        {store, covered_days(store_sources, known, from, to, if(store == "google_play", do: google_months))}
      end)

    stores =
      Enum.filter(source_stores, fn store ->
        Map.has_key?(row_days, store) or
          Enum.any?(sources, &(&1.store == store and &1.sales_enabled and not is_nil(&1.sales_synced_through)))
      end)

    index(%{
      sales_rows: Enum.map(sales_rows, &Map.put_new(&1, :store, "apple")),
      eng_rows: apple_eng ++ google_eng,
      sources: sources,
      source_stores: source_stores,
      stores: stores,
      covered_by_store: covered_by_store,
      covered: combined_coverage(stores, covered_by_store),
      presence: presence,
      presence_by_store: presence_by_store,
      range: range
    })
  end

  defp scope_to_apps(stores, nil, _apps, _sales, _eng), do: stores

  defp scope_to_apps(stores, _selection, apps, sales_rows, eng_rows) do
    relevant =
      Enum.flat_map(apps, fn app ->
        [
          if(app.apple_id not in [nil, ""], do: "apple"),
          if(app.google_package_name not in [nil, ""], do: "google_play")
        ]
      end) ++ Enum.map(sales_rows, &Map.get(&1, :store, "apple")) ++ Enum.map(eng_rows, & &1.store)

    case Enum.filter(stores, &(&1 in relevant)) do
      [] -> stores
      scoped -> scoped
    end
  end

  # Days every store of the combination has imported (a single store: its own days; no store: none).
  defp combined_coverage([], _by_store), do: MapSet.new()

  defp combined_coverage(stores, by_store) do
    stores |> Enum.map(&Map.get(by_store, &1, MapSet.new())) |> Enum.reduce(&MapSet.intersection/2)
  end

  defp empty_presence do
    %{
      sales_rows: 0,
      sales_max_date: nil,
      analytics_rows: 0,
      analytics_max_date: nil,
      install_rows: 0,
      install_max_date: nil,
      subscription_rows: 0,
      finance_rows: 0
    }
  end

  @doc false
  # The same loaded data for one store: its rows, sources, coverage and presence counts.
  def restrict(data, store) do
    data
    |> Map.merge(%{
      sales_rows: Enum.filter(data.sales_rows, &(&1.store == store)),
      eng_rows: Enum.filter(data.eng_rows, &(&1.store == store)),
      sources: Enum.filter(data.sources, &(&1.store == store)),
      covered: Map.get(data.covered_by_store, store, MapSet.new()),
      presence: Map.get(data.presence_by_store, store, empty_presence()),
      stores: [store],
      source_stores: [store]
    })
    |> index()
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
  # Days with imported data of the sources of ONE store: days with sales rows or a complete import, plus the
  # contiguous synced range of every source that is not backfilling.
  #
  # Google Play writes one report file per month: when `google_months` (first days of the months with a complete sales
  # import) is given, a month counts from its first day to its last day - for the running month to
  # `sales_synced_through` - and a month that was never imported does not count, even between `history_from` and the
  # newest file (the source status lists such months as missing). Without any import record the range
  # `history_from..sales_synced_through` is used, like for Apple.
  def covered_days(sources, known_days, from, to, google_months \\ nil) do
    earliest = Enum.min(known_days, Date, fn -> nil end)

    synced =
      case google_months do
        [_ | _] ->
          through =
            sources |> Enum.map(& &1.sales_synced_through) |> Enum.reject(&is_nil/1) |> Enum.max(Date, fn -> nil end)

          for month <- google_months,
              last when not is_nil(last) <- [month_last_day(month, through)],
              day <- Rollup.days(Rollup.max_date(month, from), Rollup.min_date(last, to)),
              do: day

        _ ->
          for source <- sources,
              source.sales_enabled,
              source.status != "backfilling",
              through = source.sales_synced_through,
              start = source.history_from || earliest,
              day <- Rollup.days(Rollup.max_date(start, from), Rollup.min_date(through, to)),
              do: day
      end

    known_days |> MapSet.union(MapSet.new(synced)) |> MapSet.filter(&in_range?(&1, from, to))
  end

  # The last covered day of an imported month: its end, or the newest order day for the running month.
  defp month_last_day(month, through) do
    last = Date.end_of_month(month)

    cond do
      is_nil(through) -> last
      Date.compare(through, month) == :lt -> nil
      Date.compare(through, last) == :lt -> through
      true -> last
    end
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
      cond do
        has_rows? ->
          data.sales_by_day
          |> Enum.filter(fn {date, _} -> in_range?(date, from, to) end)
          |> Enum.map(&elem(&1, 1))
          |> Rollup.merge_all()

        # A single day the stores have delivered without any sale is zero, not unknown.
        from == to and MapSet.member?(data.covered, from) ->
          Rollup.new(if(data.stores == ["google_play"], do: "google_play"))

        true ->
          nil
      end

    %{
      kpis: Rollup.kpis(acc, period_eng(data, {from, to}), financial?, currency),
      series:
        from
        |> Filters.buckets(to, filters.granularity)
        |> Enum.map(&bucket_entry(data, &1, not is_nil(acc), financial?, currency))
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
        true -> merged || Rollup.new(if(data.stores == ["google_play"], do: "google_play"))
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

  @doc false
  # Availability of the data in scope. With several stores it is built per store (`:stores`, each with its own
  # sources, coverage and presence counts) and then combined; `app_scope?` marks per-app data whose presence counts
  # come from the loaded rows instead of the tenant-wide counts.
  def availability_for(ctx, data, range, presence \\ nil) do
    per_store =
      Map.new(data.source_stores, fn store ->
        store_data = restrict(data, store)

        store_presence =
          if presence, do: app_presence(store_data, range, store_data.presence), else: store_data.presence

        {store, build_availability(store_data.sources, store_data.covered, store_presence, range, ctx)}
      end)

    case Map.values(per_store) do
      [] -> build_availability(data.sources, data.covered, presence || data.presence, range, ctx)
      [single] -> Map.put(single, :stores, per_store)
      _many -> combine_availability(per_store, data, range)
    end
  end

  @doc false
  # The availability of a combination of stores: the status of the stores that have data, the oldest `data_through`
  # (all stores are complete up to it), the missing days of any of them and the notes of each, prefixed by the store.
  def combine_availability(per_store, data, {from, to}) do
    list = for store <- @stores, avail = Map.get(per_store, store), do: {store, avail}
    with_data = Enum.filter(list, fn {_s, a} -> a.status in [:ok, :partial, :stale] end)
    statuses = Enum.map(with_data, fn {_s, a} -> a.status end)

    status =
      cond do
        with_data == [] -> if Enum.all?(list, fn {_s, a} -> a.status == :no_source end), do: :no_source, else: :empty
        Enum.all?(statuses, &(&1 == :ok)) -> :ok
        Enum.all?(statuses, &(&1 == :stale)) -> :stale
        true -> :partial
      end

    through =
      with_data |> Enum.map(fn {_s, a} -> a.data_through end) |> Enum.reject(&is_nil/1) |> Enum.min(Date, fn -> nil end)

    missing =
      with_data
      |> Enum.flat_map(fn {_s, a} -> a.missing_days end)
      |> Enum.concat(if(status == :ok, do: [], else: uncovered_by_all(data, from, to, through)))
      |> Enum.uniq()
      |> Enum.sort(Date)
      |> Enum.take(62)

    notes =
      for {store, a} <- list, a.note != nil do
        {store, a.note}
      end

    %{
      status: status,
      last_success_at:
        list
        |> Enum.map(fn {_s, a} -> a.last_success_at end)
        |> Enum.reject(&is_nil/1)
        |> Enum.max(DateTime, fn -> nil end),
      data_through: through,
      missing_days: missing,
      note: combined_note(status, notes, with_data),
      source_count: list |> Enum.map(fn {_s, a} -> a.source_count end) |> Enum.sum(),
      measures:
        Enum.reduce(list, %{sales: false, analytics: false, subscriptions: false, finance: false, installs: false}, fn
          {_s, a}, acc -> Map.new(acc, fn {k, v} -> {k, v or Map.get(a.measures, k, false)} end)
        end),
      stores: Map.new(list)
    }
  end

  # Days up to the oldest `data_through` that at least one coverage store has not imported.
  defp uncovered_by_all(%{stores: stores} = data, from, to, through) when stores != [] and not is_nil(through) do
    from |> Rollup.days(Rollup.min_date(to, through)) |> Enum.reject(&MapSet.member?(data.covered, &1))
  end

  defp uncovered_by_all(_data, _from, _to, _through), do: []

  defp combined_note(:no_source, _notes, _with_data), do: Availability.no_source().note

  defp combined_note(_status, [], _with_data), do: nil

  defp combined_note(_status, notes, _with_data) do
    %{
      de: Enum.map_join(notes, " ", fn {store, note} -> "#{store_name(store)}: #{note.de}" end),
      en: Enum.map_join(notes, " ", fn {store, note} -> "#{store_name(store)}: #{note.en}" end)
    }
  end

  @doc "Display name of a store: apple is the App Store, google_play is Google Play."
  @spec store_name(store() | nil) :: String.t()
  def store_name("apple"), do: "App Store"
  def store_name("google_play"), do: "Google Play"
  def store_name(other), do: to_string(other)

  @doc false
  # Pure availability for a range (see `MetriOwl.Sales.Availability`).
  def build_availability(sources, covered, presence, {from, to}, ctx) do
    latest = Filters.latest_report_day(ctx.today)
    horizon = Rollup.min_date(to, latest)
    install_rows = Map.get(presence, :install_rows, 0)
    synced = sources |> Enum.map(& &1.sales_synced_through) |> Enum.reject(&is_nil/1) |> Enum.max(Date, fn -> nil end)

    data_through =
      Rollup.max_date(Rollup.max_date(synced, presence.sales_max_date), Map.get(presence, :install_max_date))

    rows = presence.sales_rows
    has_data? = rows > 0 or install_rows > 0
    lag = data_through && Date.diff(horizon, data_through)
    stale? = not is_nil(lag) and lag > 2

    store =
      sources
      |> Enum.map(& &1.store)
      |> Enum.uniq()
      |> then(fn
        [one] -> one
        _ -> nil
      end)

    missing =
      if data_through,
        do: from |> Rollup.days(Rollup.min_date(horizon, data_through)) |> Enum.reject(&MapSet.member?(covered, &1)),
        else: []

    flags = source_flags(sources)

    status =
      cond do
        sources == [] and not has_data? -> :no_source
        not has_data? and stale? -> :stale
        not has_data? -> :empty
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
      note: availability_note(status, flags, data_through, missing, store),
      source_count: length(sources),
      measures: %{
        sales: rows > 0,
        analytics: presence.analytics_rows > 0,
        installs: install_rows > 0,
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

  defp availability_note(:no_source, _flags, _through, _missing, _store), do: Availability.no_source().note

  defp availability_note(status, flags, through, missing, store) do
    google? = store == "google_play"

    cond do
      status == :stale and google? ->
        text(
          "Die Daten reichen nur bis #{AlertText.date(through, "de")} (letzter Tag der importierten Monatsdatei); Google aktualisiert die Datei des laufenden Monats einmal täglich.",
          "Data is only available through #{through} (last day of the imported monthly file); Google updates the file of the running month once a day."
        )

      status == :stale ->
        text(
          "Die Daten reichen nur bis #{AlertText.date(through, "de")} (Apple-Berichtstag, PT); neuere Berichte fehlen noch.",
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
          "#{if google?, do: "Google", else: "Apple"} hat die Abrufrate begrenzt; der Import wird später fortgesetzt.",
          "#{if google?, do: "Google", else: "Apple"} has rate limited requests; the import resumes later."
        )

      status == :partial and google? ->
        text(
          "Für #{length(missing)} Tage im Zeitraum liegt keine importierte Monatsdatei vor.",
          "#{length(missing)} days in the period have no imported monthly file."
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
    base = Map.delete(base, :stores)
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

  # Availability of the Google Play install statistics (funnel tab): rows can be absent because the report is not
  # readable (capability) or the bucket holds no file yet - never zero.
  defp install_availability(ctx, data, {from, to}) do
    presence = data.presence
    base = build_availability(data.sources, data.covered, presence, {from, to}, ctx)
    rows = Map.get(presence, :install_rows, 0)
    through = Map.get(presence, :install_max_date)
    horizon = Rollup.min_date(to, Filters.latest_report_day(ctx.today))
    wanted? = Enum.any?(data.sources, & &1.analytics_enabled)
    capability = data.sources |> Enum.map(&capability(&1, "analytics")) |> Enum.find("unknown", &(&1 != "unknown"))

    {status, note} =
      cond do
        data.sources == [] and rows == 0 ->
          {:no_source, Availability.no_source().note}

        rows == 0 and not wanted? ->
          {:empty,
           text(
             "Die Installationsstatistiken sind für diese Quelle nicht aktiviert; Installationen fehlen deshalb.",
             "Install statistics are not enabled for this source, so installs are missing."
           )}

        rows == 0 and capability == "forbidden" ->
          hint = GoogleErrors.capability_hint("analytics", "forbidden", "de")
          hint_en = GoogleErrors.capability_hint("analytics", "forbidden", "en")
          {:empty, text(hint, hint_en)}

        rows == 0 ->
          {:empty,
           text(
             "Noch keine Installationsdaten im Zeitraum: Google legt die Dateien nur für Apps mit hinterlegtem Paketnamen ab und braucht bei neuen Konten einige Tage.",
             "No install data in this period yet: Google only provides the files for apps with a package name and needs a few days for new accounts."
           )}

        through && Date.diff(horizon, through) > 3 ->
          {:stale,
           text(
             "Die Installationsdaten reichen nur bis #{through}.",
             "Install data is only available through #{through}."
           )}

        true ->
          {:ok,
           text(
             "Installationen sind tägliche Nutzer-Installationen laut Google-Bericht; sie sind nicht mit Apples Downloads gleichzusetzen. Welche Zeitzone die Tage haben, ist nicht geprüft.",
             "Installs are daily user installs according to the Google report; they are not equal to Apple downloads. The time zone of the days has not been verified."
           )}
      end

    %{base | status: status, note: note, data_through: through, missing_days: []}
    |> Map.delete(:stores)
  end

  defp capability(source, key) do
    case SQL.decode(source[:capabilities_json], %{}) do
      %{} = map -> map[key] || "unknown"
      _ -> "unknown"
    end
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

  defp finance_availability(sources, rows, store \\ "apple") do
    enabled? = Enum.any?(sources, & &1.finance_enabled)

    {status, note} =
      cond do
        sources == [] and rows == [] ->
          {:no_source, Availability.no_source().note}

        rows == [] and not enabled? ->
          {:empty, text("Finanzberichte sind nicht aktiviert.", "Finance reports are not enabled.")}

        rows == [] and store == "google_play" ->
          {:empty,
           text(
             "Google legt den Earnings-Bericht nach Ende des Monats im Bucket ab; es liegen noch keine Zeilen vor.",
             "Google adds the earnings report to the bucket after the month has ended; no lines are available yet."
           )}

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
      measures:
        Map.merge(%{sales: false, analytics: false, installs: false, subscriptions: false, finance: false}, measures)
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
