defmodule ReviewRelay.Sales.Combined do
  @moduledoc """
  Sales and reviews on one time axis ("what happened in the same period"). **Owner: intelligence agent (3). Consumer:
  UI agent (combined chart on `/sales` and `/sales/apps/:id`), `Sales.Insights`, `Sales.Reports`.** Additions to the
  contract: `incidents` markers (result and per bucket) and the longer `caveat` text.

  ## Wording and honesty

  Everything here is **correlation, not causation**. UI texts, insights and AI prompts built on this data say
  "coincides with" / "in the same period" – never "caused by". Release markers are dates on which a version
  *appeared in our release-note sync* (`ReleaseNote.released_at`), not proof that a release changed anything.

  ## Rules

  Same access rules as `ReviewRelay.Sales.Metrics`: actor first, restrict to `Sales.Access.scope/1`, money only for
  financial actors, `nil` = no data (never `0`), Pacific report days, buckets from `Filters.buckets/3`.

  ## Shapes

  * `t:bucket/0` – per `Filters.buckets/3` bucket:
    * `date`, `period_end`, `days`, `partial`, `complete` as in `Metrics.bucket/0` (`complete` needs every active store)
    * `downloads` (Apple first-time + re-downloads, Sales reports) – `nil` without Apple data
    * `installs` (Google Play daily user installs, install statistics) – `nil` without Google data. The two are
      different measures and are drawn as two series, never added
    * `units_sold` – net units of paid apps, IAP and subscriptions of both stores
    * `proceeds` – `Money.t() | nil`, Apple only, **omitted** for non-financial actors
    * `revenue` – customer billing per currency of both stores, **omitted** for non-financial actors
    * `review_count` – reviews received in the bucket (all stores of the filtered apps; with a store filter only that
      store's reviews), `0` is a real value when the review sync covered the period; `nil` if no review data exists
      for the period
    * `avg_rating` – mean star rating of those reviews, `nil` without reviews
    * `negative_reviews` – reviews with 1 or 2 stars
    * `reviews_by_store` – the same three figures per review source (`"app_store"`, `"google_play"`)
    * `releases` – `[release_marker]` released in the bucket (with a store filter only releases of that store)
  * `t:release_marker/0` – `%{app_id, app_name, version, platform, source, store, released_at}` (`released_at`
    `DateTime` UTC; `store` is `"apple"` or `"google_play"`, from the release source).
  * `t:result/0` – buckets, the totals of the whole period (`totals`: same keys as a bucket without the span keys),
    all release markers of the range, `review_availability` (are reviews synced for the period?) and the sales
    `availability`, plus the fixed `note` text about correlation.
  """

  alias ReviewRelay.Actor
  alias ReviewRelay.Sales.{Access, Availability, Filters, Metrics, Money, Query, Stats}

  @type release_marker :: %{
          app_id: String.t(),
          app_name: String.t(),
          version: String.t(),
          platform: String.t() | nil,
          source: String.t() | nil,
          store: String.t() | nil,
          released_at: DateTime.t() | nil
        }

  @type review_figures :: %{
          count: non_neg_integer() | nil,
          avg_rating: float() | nil,
          negative: non_neg_integer() | nil
        }

  @type bucket :: %{
          required(:date) => Date.t(),
          required(:period_end) => Date.t(),
          required(:days) => pos_integer(),
          required(:partial) => boolean(),
          required(:complete) => boolean(),
          required(:downloads) => non_neg_integer() | nil,
          required(:installs) => non_neg_integer() | nil,
          required(:units_sold) => non_neg_integer() | nil,
          optional(:proceeds) => Money.t() | nil,
          optional(:revenue) => Money.t() | nil,
          required(:review_count) => non_neg_integer() | nil,
          required(:avg_rating) => float() | nil,
          required(:negative_reviews) => non_neg_integer() | nil,
          required(:reviews_by_store) => %{String.t() => review_figures()},
          required(:releases) => [release_marker()],
          required(:incidents) => [incident_marker()]
        }

  @typedoc "Incident created in the range (marker only: no review texts)."
  @type incident_marker :: %{
          id: String.t(),
          app_id: String.t(),
          app_name: String.t(),
          title: String.t(),
          severity: String.t(),
          status: String.t(),
          app_version: String.t() | nil,
          created_at: DateTime.t(),
          resolved_at: DateTime.t() | nil
        }

  @type totals :: %{
          required(:downloads) => non_neg_integer() | nil,
          required(:installs) => non_neg_integer() | nil,
          optional(:proceeds) => Money.t() | nil,
          optional(:revenue) => Money.t() | nil,
          required(:review_count) => non_neg_integer() | nil,
          required(:avg_rating) => float() | nil,
          required(:negative_reviews) => non_neg_integer() | nil
        }

  @type result :: %{
          filters: Filters.t(),
          financial?: boolean(),
          buckets: [bucket()],
          totals: totals(),
          releases: [release_marker()],
          incidents: [incident_marker()],
          review_availability: Availability.t(),
          availability: Availability.t(),
          note: Metrics.text(),
          caveat: Metrics.text()
        }

  @doc """
  Combined series for the filters (`opts`: `today:` for tests). Reviews are not filtered by country or by their own
  platform field (territory and platform are not comparable to Apple's report fields); a store filter, or a platform
  filter that implies one store (`"android"` → Google Play), restricts reviews and release markers to that store.
  Sales and reviews share the buckets.
  Without an accessible tenant/app the result has no buckets and `availability.status: :no_source` / `:empty`.
  """
  @spec series(Actor.t(), Filters.t(), keyword()) :: result()
  def series(actor, filters, opts \\ []) do
    with %{} = ctx <- Query.ctx(actor, opts), %{} = q <- Query.params(ctx, filters) do
      range = {filters.from, filters.to}
      data = Metrics.load(ctx, q, range, nil)
      period = Metrics.period(data, filters, range, ctx.financial?)

      review_source = review_source(Map.get(filters, :store) || platform_store(Map.get(filters, :platform)))

      {reviews, review_total, releases, incidents} =
        Query.run(ctx, fn ->
          {Query.review_rows(ctx, q.apps, filters.from, filters.to, review_source),
           Query.reviews_until(ctx, q.apps, filters.to, review_source),
           Query.releases(ctx, q.apps, filters.from, filters.to),
           Query.incidents(ctx, q.apps, filters.from, filters.to)}
        end)

      review_data? = review_total > 0

      # A store filter applies to the reviews and release markers too: Google Play figures never sit next to App
      # Store reviews or App Store releases.
      markers =
        releases
        |> Enum.map(&release_marker/1)
        |> Enum.filter(&(is_nil(review_source) or &1.source == review_source))

      incident_markers = Enum.map(incidents, &incident_marker/1)

      buckets =
        Enum.map(period.series, fn bucket ->
          in_bucket = fn day -> in_range?(day, bucket.date, bucket.period_end) end

          in_reviews = Enum.filter(reviews, &in_bucket.(&1.day))

          bucket
          |> Map.take(base_keys(ctx.financial?))
          |> Map.merge(review_figures(in_reviews, review_data?))
          |> Map.put(:reviews_by_store, reviews_by_store(in_reviews, review_data?))
          |> Map.put(:releases, Enum.filter(markers, &in_bucket.(release_day(&1))))
          |> Map.put(:incidents, Enum.filter(incident_markers, &in_bucket.(incident_day(&1))))
        end)

      %{
        filters: filters,
        financial?: ctx.financial?,
        buckets: buckets,
        totals: totals(period.kpis, reviews, review_data?, ctx.financial?),
        releases: markers,
        incidents: incident_markers,
        review_availability: review_availability(review_total, reviews),
        availability: Metrics.availability_for(ctx, data, range),
        note: note(),
        caveat: caveat()
      }
    else
      reason -> empty(actor, filters, reason)
    end
  end

  defp empty(actor, filters, reason) do
    availability = if reason == :none, do: no_apps(), else: Availability.no_source()

    %{
      filters: filters,
      financial?: Access.financial?(actor),
      buckets: [],
      totals: %{downloads: nil, installs: nil, review_count: nil, avg_rating: nil, negative_reviews: nil},
      releases: [],
      incidents: [],
      review_availability: availability,
      availability: availability,
      note: note(),
      caveat: caveat()
    }
  end

  defp no_apps do
    %{
      Availability.no_source()
      | status: :empty,
        note: %{de: "Für dich sind keine Apps freigegeben.", en: "No apps are available to you."}
    }
  end

  defp base_keys(true),
    do: [:date, :period_end, :days, :partial, :complete, :downloads, :installs, :units_sold, :proceeds, :revenue]

  defp base_keys(false), do: [:date, :period_end, :days, :partial, :complete, :downloads, :installs, :units_sold]

  # Reviews per store (review source); a store without reviews in the bucket has `count: 0` when the review sync has
  # data at all.
  defp reviews_by_store(_rows, false), do: %{}

  defp reviews_by_store(rows, true) do
    rows
    |> Enum.group_by(& &1.source)
    |> Map.new(fn {source, list} ->
      figures = review_figures(list, true)
      {source, %{count: figures.review_count, avg_rating: figures.avg_rating, negative: figures.negative_reviews}}
    end)
  end

  defp review_figures(_rows, false), do: %{review_count: nil, avg_rating: nil, negative_reviews: nil}

  defp review_figures(rows, true) do
    count = rows |> Enum.map(& &1.n) |> Enum.sum()
    sum = rows |> Enum.map(& &1.sum) |> Enum.sum()

    %{
      review_count: count,
      avg_rating: Stats.ratio(sum, count),
      negative_reviews: rows |> Enum.map(& &1.negative) |> Enum.sum()
    }
  end

  defp totals(kpis, reviews, review_data?, financial?) do
    base =
      Map.take(
        kpis,
        if(financial?, do: [:downloads, :installs, :proceeds, :revenue], else: [:downloads, :installs])
      )

    Map.merge(base, review_figures(reviews, review_data?))
  end

  defp review_availability(0, _rows) do
    %{
      Availability.no_source()
      | note: %{de: "Es sind noch keine Bewertungen synchronisiert.", en: "No reviews have been synced yet."}
    }
  end

  defp review_availability(_total, rows) do
    base = %{Availability.no_source() | status: :ok, note: nil, source_count: 1}

    if rows == [],
      do: %{base | status: :empty, note: %{de: "Keine Bewertungen im Zeitraum.", en: "No reviews in this period."}},
      else: base
  end

  defp release_marker(row) do
    %{
      app_id: row.app_id,
      app_name: row.app_name,
      version: row.version,
      platform: row.platform,
      source: row.source,
      store: store_of_source(row.source),
      released_at: row.released_at
    }
  end

  defp platform_store(nil), do: nil
  defp platform_store(platform), do: Filters.store_of_platform(platform)

  defp review_source("apple"), do: "app_store"
  defp review_source("google_play"), do: "google_play"
  defp review_source(_store), do: nil

  defp store_of_source("app_store"), do: "apple"
  defp store_of_source("google_play"), do: "google_play"
  defp store_of_source(_), do: nil

  defp incident_marker(row) do
    Map.take(row, [:id, :app_id, :app_name, :title, :severity, :status, :app_version, :created_at, :resolved_at])
  end

  defp release_day(%{released_at: released_at}), do: Filters.pacific_date(released_at)
  defp incident_day(%{created_at: created_at}), do: Filters.pacific_date(created_at)

  defp in_range?(day, from, to), do: Date.compare(day, from) != :lt and Date.compare(day, to) != :gt

  @doc "The fixed correlation-is-not-causation note shown below combined charts."
  @spec note() :: Metrics.text()
  def note do
    %{
      de: "Ereignisse im selben Zeitraum – ein zeitlicher Zusammenhang ist kein Beleg für eine Ursache.",
      en: "Events in the same period – a coincidence in time is not evidence of a cause."
    }
  end

  @doc """
  The longer caveat text for the combined chart (German and English): what the markers mean and why the lines
  must not be read as cause and effect.
  """
  @spec caveat() :: Metrics.text()
  def caveat do
    %{
      de:
        "Verkäufe und Bewertungen werden nebeneinander gezeigt. Release-Markierungen sind Zeitpunkte, an denen eine Version in der Release-Synchronisierung erschien, nicht Beweise für eine Wirkung. Korrelation ist keine Kausalität: Saisonalität, Aktionen, Wettbewerb und Store-Änderungen wirken ebenfalls.",
      en:
        "Sales and reviews are shown side by side. Release markers are times at which a version appeared in the release sync, not proof of an effect. Correlation is not causation: seasonality, promotions, competition and store changes matter as well."
    }
  end
end
