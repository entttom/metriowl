defmodule ReviewRelay.Sales.Metrics do
  @moduledoc """
  Read model of the sales area: KPIs, series, breakdowns, funnel, subscriptions, payouts and the availability of the
  data. **Owner: intelligence agent (3). Consumer: UI agent (5), `Sales.Reports`, `Sales.Export`, `Sales.Insights`.**
  This module is a stub (well-formed *empty* results, never numbers); the owner replaces the bodies and keeps the
  signatures and the shapes below. The shapes are the contract with the UI.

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
  alias ReviewRelay.Sales.{Availability, Filters, Kpis, Money}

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
  KPIs of the period, the comparison period and the series (see the moduledoc). The stub returns all-`nil` KPIs,
  empty series and `availability.status: :no_source`.
  """
  @spec overview(Actor.t(), Filters.t()) :: overview()
  def overview(actor, filters) do
    financial? = financial?(actor)

    %{
      filters: filters,
      financial?: financial?,
      kpis: %{current: Kpis.empty(financial?), previous: nil, delta: nil},
      previous_range: Filters.compare_range(filters),
      series: [],
      previous_series: [],
      currencies: [],
      availability: Availability.no_source()
    }
  end

  @doc "Breakdown by country (`Kpis` keys + `country`, `share_of_downloads`), at most 250 rows."
  @spec by_country(Actor.t(), Filters.t()) :: [country_row()]
  def by_country(_actor, _filters), do: []

  @doc "Breakdown by platform (`ios`, `macos`, `tvos`, `visionos`, `other`)."
  @spec by_platform(Actor.t(), Filters.t()) :: [platform_row()]
  def by_platform(_actor, _filters), do: []

  @doc "Breakdown by product (app, in-app purchase, subscription), at most 250 rows."
  @spec by_product(Actor.t(), Filters.t()) :: [product_row()]
  def by_product(_actor, _filters), do: []

  @doc "One entry per accessible app (also apps without data: their KPIs are `nil`, `availability` says why)."
  @spec apps_overview(Actor.t(), Filters.t()) :: [apps_overview_row()]
  def apps_overview(_actor, _filters), do: []

  @doc "Impressions to page views to downloads from the Analytics reports (see `t:funnel/0`)."
  @spec funnel(Actor.t(), Filters.t()) :: funnel()
  def funnel(_actor, filters) do
    %{
      filters: filters,
      impressions: nil,
      page_views: nil,
      first_downloads: nil,
      redownloads: nil,
      downloads: nil,
      conversion: %{
        view_rate: nil,
        download_rate: nil,
        formulas: formulas(),
        previous: nil,
        note: nil
      },
      series: [],
      by_country: [],
      availability: Availability.no_source()
    }
  end

  @doc "Subscription events and states (counts only, see `t:subscriptions/0`)."
  @spec subscriptions(Actor.t(), Filters.t()) :: subscriptions()
  def subscriptions(_actor, filters) do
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
      availability: Availability.no_source()
    }
  end

  @doc """
  Finance report earnings per fiscal month – **financial actors only**: everybody else (and `app_ids` outside the
  scope; finance data needs `app_ids == :all`) gets `{:error, :forbidden}`. The months overlapping `filters.from..to`
  are returned, newest first.
  """
  @spec payouts(Actor.t(), Filters.t()) :: {:ok, payouts()} | {:error, :forbidden}
  def payouts(actor, _filters) do
    if financial?(actor) do
      {:ok,
       %{
         months: [],
         availability: Availability.no_source(),
         note: %{
           de: "Finanzberichte zeigen Verdienste je Apple-Geschäftsmonat, keine Banküberweisungen.",
           en: "Finance reports show earnings per Apple fiscal month, not bank payments."
         }
       }}
    else
      {:error, :forbidden}
    end
  end

  @doc """
  Availability of the data for the filters (no figures). Cheap: the UI calls it for banners ("data through <date> PT",
  "stale", "connect a source"). See `ReviewRelay.Sales.Availability`.
  """
  @spec availability(Actor.t(), Filters.t()) :: Availability.t()
  def availability(_actor, _filters), do: Availability.no_source()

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

  # Stub-time check; the owner replaces it with `ReviewRelay.Sales.Access.financial?/1`.
  defp financial?(actor), do: is_map(actor) and Map.get(actor, :financial?) == true
end
