defmodule MetriOwl.ASO.Conversion do
  @moduledoc """
  Product page conversion around listing changes (before/after). **Owner: ASO agent (4), built on
  `MetriOwl.Sales.Metrics.funnel/2`'s data (Analytics reports). Consumer: UI agent (tab "Conversion").**
  Without Analytics reports the report is empty and `availability.status` says why (`"—"` in the UI, never `0`).

  ## Semantics

  * `before_after` – for each listing change we observed (`AsoListingSnapshot` that differs from the previous
    snapshot of the same listing; the first snapshot is a baseline, not a change; newest first, at most 20) with
    its observation date inside the filter period: the funnel of the `window_days` (default 14) **before** vs. the
    same number of days **after** the *observation* day. The observation day itself is in neither window. We only
    know **when we saw** the change, never when it was published ("observed, not necessarily published at this
    time"), so every entry says so (caveat `observed_not_published`).
    Entry: `%{snapshot_id, store, locale, observed_at, changed_fields, window_days, before, after, delta, confidence,
    caveats, countries}` where `before`/`after` are `t:funnel_kpis/0`, `delta` the ratio change (`Stats.pct_change/2`)
    per key, `countries` the same comparison per country (top 10 by page views).
  * **Equal-length windows and a minimum sample:** the after window is cut to the report days that exist yet
    (the windows then both shrink to the same length). A side needs at least 5 days with data and 50 product page
    views, otherwise the delta is suppressed (`nil`) and the confidence is `:low`.
  * `by_country` – `Metrics.funnel_country_row` entries for the filtered period.
  * `availability` – `Sales.Availability` of the filtered period; without Analytics reports there is no conversion
    data (`nil`, "—").
  * **Correlation is not causation.** Every entry carries the caveat `correlation_not_causation`; texts say
    "coincides with". Confidence comes from `Sales.Stats.classify_confidence/1` (small samples, overlapping changes
    and incomplete days lower it). A listing change is one of many things that can move conversion (seasonality,
    releases, ads, ratings), and the funnel covers all countries unless a country filter is set.
  """

  alias MetriOwl.Actor
  alias MetriOwl.ASO.{Access, Listings}
  alias MetriOwl.Sales.{Availability, Filters, Insights, Metrics, Stats}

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
          caveats: [Insights.caveat()],
          countries: [map()]
        }

  @type report :: %{
          before_after: [entry()],
          by_country: [Metrics.funnel_country_row()],
          availability: Availability.t()
        }

  @default_window 14
  @min_days 5
  @min_page_views 50
  @max_entries 20
  @kpi_keys [:impressions, :page_views, :first_downloads, :view_rate, :download_rate]

  @doc """
  Filters of a conversion report from request parameters (`from`, `to`, `period`, `country`, string or atom keys;
  everything else uses the defaults of `Sales.Filters.normalize_filters/2`). Options: `today` (a `Date`).
  """
  @spec filters(map(), keyword()) :: Filters.t()
  def filters(params, opts \\ []) when is_map(params) do
    params
    |> Map.new(fn {key, value} -> {to_string(key), value} end)
    |> Map.take(["from", "to", "period", "country"])
    |> Filters.normalize_filters(today: Keyword.get_lazy(opts, :today, &Filters.pacific_today/0))
  end

  @doc """
  Conversion report of one app for the filters (the app is forced into `filters.app_ids`). Options: `window_days`
  (default #{@default_window}), `today` (a `Date`, default today in Pacific time – for tests), `metrics` (the module that
  answers `funnel/2`, default `Sales.Metrics` – tests inject a fake).
  """
  @spec report(Actor.t(), String.t(), Filters.t(), keyword()) :: report()
  def report(actor, app_id, filters, opts \\ []) do
    case Access.fetch_app(actor, app_id) do
      {:ok, app} -> build(actor, app, filters, opts)
      {:error, _} -> %{before_after: [], by_country: [], availability: Availability.no_source()}
    end
  end

  defp build(actor, app, filters, opts) do
    filters = Map.merge(filters, %{app_ids: [app.id]})
    metrics = Keyword.get(opts, :metrics, Metrics)
    funnel = metrics.funnel(actor, filters)
    window = max(Keyword.get(opts, :window_days, @default_window), 1)
    latest = Filters.latest_report_day(Keyword.get(opts, :today) || Filters.pacific_today())

    snapshots =
      actor
      |> Listings.app_history(app.id)
      |> Enum.reject(&(&1.baseline? or &1.changed_fields == []))

    entries =
      snapshots
      |> Enum.filter(&in_period?(&1, filters))
      |> Enum.take(@max_entries)
      |> Enum.map(&entry(actor, &1, snapshots, filters, {window, latest, metrics}))

    %{before_after: entries, by_country: funnel.by_country, availability: funnel.availability}
  end

  defp in_period?(snapshot, filters) do
    day = Filters.pacific_date(snapshot.observed_at)
    Date.compare(day, filters.from) != :lt and Date.compare(day, filters.to) != :gt
  end

  defp entry(actor, snapshot, all_snapshots, filters, {window, latest, metrics}) do
    day = Filters.pacific_date(snapshot.observed_at)
    days_after = max(Date.diff(latest, day), 0)
    effective = min(window, days_after)

    {before_funnel, after_funnel} =
      if effective > 0 do
        {funnel_for(metrics, actor, filters, Date.add(day, -effective), Date.add(day, -1)),
         funnel_for(metrics, actor, filters, Date.add(day, 1), Date.add(day, effective))}
      else
        {nil, nil}
      end

    before_kpis = kpis(before_funnel)
    after_kpis = kpis(after_funnel)
    overlap? = overlapping?(snapshot, all_snapshots, day, effective)
    sufficient? = sufficient?(before_funnel, after_funnel)

    %{
      snapshot_id: snapshot.id,
      store: snapshot.store,
      locale: snapshot.locale,
      observed_at: snapshot.observed_at,
      changed_fields: snapshot.changed_fields,
      window_days: effective,
      before: before_kpis,
      after: after_kpis,
      delta: if(sufficient?, do: delta(before_kpis, after_kpis)),
      confidence: confidence(before_funnel, after_funnel, effective, sufficient?, overlap?),
      caveats: caveats(before_funnel, after_funnel, window, effective, sufficient?, overlap?, filters),
      countries: countries(before_funnel, after_funnel, sufficient?)
    }
  end

  defp funnel_for(metrics, actor, filters, from, to) do
    metrics.funnel(actor, %{filters | from: from, to: to, granularity: :day, compare: :none})
  end

  defp kpis(nil), do: Map.new(@kpi_keys, &{&1, nil})

  defp kpis(funnel) do
    %{
      impressions: funnel.impressions,
      page_views: funnel.page_views,
      first_downloads: funnel.first_downloads,
      view_rate: funnel.conversion.view_rate,
      download_rate: funnel.conversion.download_rate
    }
  end

  defp delta(before_kpis, after_kpis),
    do: Map.new(@kpi_keys, fn key -> {Atom.to_string(key), Stats.pct_change(after_kpis[key], before_kpis[key])} end)

  defp days_with_data(funnel), do: Enum.count(funnel.series, &(is_integer(&1.page_views) and &1.complete))

  defp sufficient?(before_funnel, after_funnel) do
    Enum.all?([before_funnel, after_funnel], fn funnel ->
      funnel != nil and days_with_data(funnel) >= @min_days and (funnel.page_views || 0) >= @min_page_views
    end)
  end

  defp overlapping?(snapshot, all, day, window) do
    Enum.any?(all, fn other ->
      other.id != snapshot.id and
        abs(Date.diff(Filters.pacific_date(other.observed_at), day)) <= max(window, 1)
    end)
  end

  defp confidence(_before, _after, _window, false, _overlap?), do: :low

  defp confidence(before_funnel, after_funnel, window, true, overlap?) do
    before_rates = before_funnel.series |> Enum.map(& &1.download_rate) |> Enum.reject(&is_nil/1)

    Stats.classify_confidence(%{
      samples: days_with_data(before_funnel),
      baseline: (before_funnel.page_views || 0) / max(window, 1),
      z: Stats.robust_z(after_funnel.conversion.download_rate, before_rates),
      complete?: days_with_data(before_funnel) >= window and days_with_data(after_funnel) >= window,
      overlap?: overlap?
    })
  end

  defp caveats(before_funnel, after_funnel, window, effective, sufficient?, overlap?, filters) do
    [
      {"observed_not_published", true,
       {"Beobachtet, nicht zwingend zu diesem Zeitpunkt veröffentlicht: wir sehen nur, wann wir die Änderung bemerkt haben.",
        "Observed, not necessarily published at this time: we only know when we noticed the change."}},
      {"correlation_not_causation", true,
       {"Die Veränderung fällt zeitlich mit der Listing-Änderung zusammen; Ursache und Wirkung sind damit nicht belegt (Saison, Releases, Werbung und Bewertungen wirken ebenfalls).",
        "The change coincides with the listing change in time; this does not prove cause and effect (seasonality, releases, ads and ratings also play a role)."}},
      {"all_countries", is_nil(filters.country),
       {"Die Zahlen gelten für alle Länder; eine Änderung an einer Sprachversion betrifft vor allem deren Märkte.",
        "The figures cover all countries; a change to one locale mainly affects its markets."}},
      {"no_analytics",
       before_funnel == nil or after_funnel == nil or not Availability.has_data?(before_funnel.availability),
       {"Für diesen Zeitraum liegen keine Analytics-Berichte vor.", "There are no Analytics reports for this period."}},
      {"incomplete_window", effective < window,
       {"Das Nachher-Fenster ist noch nicht vollständig (#{effective} von #{window} Tagen); beide Fenster wurden gleich kurz gewählt.",
        "The after window is not complete yet (#{effective} of #{window} days); both windows were shortened equally."}},
      {"small_sample", not sufficient? and effective > 0,
       {"Zu wenige Daten für einen Vergleich (mindestens #{@min_days} Tage und #{@min_page_views} Produktseitenaufrufe je Fenster).",
        "Too little data for a comparison (at least #{@min_days} days and #{@min_page_views} product page views per window)."}},
      {"overlapping_changes", overlap?,
       {"In diesem Zeitraum gab es weitere Listing-Änderungen.", "There were further listing changes in this period."}}
    ]
    |> Enum.filter(fn {_code, active?, _text} -> active? end)
    |> Enum.map(fn {code, _active?, {de, en}} -> %{code: code, de: de, en: en} end)
  end

  defp countries(before_funnel, after_funnel, true) do
    before_rows = Map.new(before_funnel.by_country, &{&1.country, &1})
    after_rows = Map.new(after_funnel.by_country, &{&1.country, &1})

    (Map.keys(before_rows) ++ Map.keys(after_rows))
    |> Enum.uniq()
    |> Enum.map(fn country ->
      before_kpis = country_kpis(Map.get(before_rows, country))
      after_kpis = country_kpis(Map.get(after_rows, country))
      %{country: country, before: before_kpis, after: after_kpis, delta: delta(before_kpis, after_kpis)}
    end)
    |> Enum.sort_by(&{-((&1.before.page_views || 0) + (&1.after.page_views || 0)), &1.country})
    |> Enum.take(10)
  end

  defp countries(_before, _after, false), do: []

  defp country_kpis(nil), do: Map.new(@kpi_keys, &{&1, nil})
  defp country_kpis(row), do: Map.new(@kpi_keys, &{&1, Map.get(row, &1)})
end
