defmodule ReviewRelay.ASO.Conversion do
  @moduledoc """
  Product page conversion around listing changes (before/after). **Owner: ASO agent (4), built on
  `ReviewRelay.Sales.Metrics.funnel/2`'s data (Analytics reports). Consumer: UI agent (tab "Conversion").**
  Stub: empty report with `availability.status: :no_source`.

  ## Semantics

  * `before_after` – for each listing change we observed (`AsoListingSnapshot`, newest first) the funnel of the
    `window_days` before vs. after the *observation* date. We only know **when we saw** the change, never when it was
    published, so the UI shows the observation date and says so; each entry carries the caveats.
    Entry: `%{snapshot_id, store, locale, observed_at, changed_fields, window_days, before, after, delta, confidence, caveats}`
    where `before`/`after` are `t:funnel_kpis/0` and `delta` is the ratio change (`Stats.pct_change/2`) per key.
  * `by_country` – `Metrics.funnel_country_row` entries for the filtered period.
  * `availability` – `Sales.Availability`; without Analytics reports there is no conversion data (`nil`, "—").
  * Correlation is not causation: texts say "coincides with"; confidence from `Sales.Stats.classify_confidence/1`
    (small samples, overlapping changes and incomplete days lower it). A listing change is one of many things that can
    move conversion (seasonality, releases, ads, ratings).
  """

  alias ReviewRelay.Actor
  alias ReviewRelay.Sales.{Availability, Filters, Insights, Metrics}

  @type funnel_kpis :: %{
          impressions: non_neg_integer() | nil,
          page_views: non_neg_integer() | nil,
          first_downloads: non_neg_integer() | nil,
          view_rate: float() | nil,
          download_rate: float() | nil
        }

  @type entry :: %{
          snapshot_id: String.t(),
          store: String.t(),
          locale: String.t(),
          observed_at: DateTime.t(),
          changed_fields: [String.t()],
          window_days: pos_integer(),
          before: funnel_kpis(),
          after: funnel_kpis(),
          delta: %{String.t() => float() | nil} | nil,
          confidence: :low | :medium | :high,
          caveats: [Insights.caveat()]
        }

  @type report :: %{
          before_after: [entry()],
          by_country: [Metrics.funnel_country_row()],
          availability: Availability.t()
        }

  @doc "Conversion report of one app for the filters (the app is forced into `filters.app_ids`)."
  @spec report(Actor.t(), String.t(), Filters.t()) :: report()
  def report(_actor, _app_id, _filters), do: %{before_after: [], by_country: [], availability: Availability.no_source()}
end
