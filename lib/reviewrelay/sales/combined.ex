defmodule ReviewRelay.Sales.Combined do
  @moduledoc """
  Sales and reviews on one time axis ("what happened in the same period"). **Owner: intelligence agent (3). Consumer:
  UI agent (combined chart on `/sales` and `/sales/apps/:id`), `Sales.Insights`, `Sales.Reports`.** Stub returning an
  empty, well-formed result.

  ## Wording and honesty

  Everything here is **correlation, not causation**. UI texts, insights and AI prompts built on this data say
  "coincides with" / "in the same period" – never "caused by". Release markers are dates on which a version
  *appeared in our release-note sync* (`ReleaseNote.released_at`), not proof that a release changed anything.

  ## Rules

  Same access rules as `ReviewRelay.Sales.Metrics`: actor first, restrict to `Sales.Access.scope/1`, money only for
  financial actors, `nil` = no data (never `0`), Pacific report days, buckets from `Filters.buckets/3`.

  ## Shapes

  * `t:bucket/0` – per `Filters.buckets/3` bucket:
    * `date`, `period_end`, `days`, `partial`, `complete` as in `Metrics.bucket/0`
    * `downloads` (first-time + re-downloads, Sales reports) – `nil` without data
    * `proceeds` – `Money.t() | nil`, **omitted** for non-financial actors
    * `review_count` – reviews received in the bucket (all stores of the filtered apps), `0` is a real value when the
      review sync covered the period; `nil` if no review data exists for the period
    * `avg_rating` – mean star rating of those reviews, `nil` without reviews
    * `negative_reviews` – reviews with 1 or 2 stars
    * `releases` – `[release_marker]` released in the bucket
  * `t:release_marker/0` – `%{app_id, app_name, version, platform, released_at}` (`released_at` `DateTime` UTC).
  * `t:result/0` – buckets, the totals of the whole period (`totals`: same keys as a bucket without the span keys),
    all release markers of the range, `review_availability` (are reviews synced for the period?) and the sales
    `availability`, plus the fixed `note` text about correlation.
  """

  alias ReviewRelay.Actor
  alias ReviewRelay.Sales.{Availability, Filters, Metrics, Money}

  @type release_marker :: %{
          app_id: String.t(),
          app_name: String.t(),
          version: String.t(),
          platform: String.t() | nil,
          released_at: DateTime.t() | nil
        }

  @type bucket :: %{
          required(:date) => Date.t(),
          required(:period_end) => Date.t(),
          required(:days) => pos_integer(),
          required(:partial) => boolean(),
          required(:complete) => boolean(),
          required(:downloads) => non_neg_integer() | nil,
          optional(:proceeds) => Money.t() | nil,
          required(:review_count) => non_neg_integer() | nil,
          required(:avg_rating) => float() | nil,
          required(:negative_reviews) => non_neg_integer() | nil,
          required(:releases) => [release_marker()]
        }

  @type totals :: %{
          required(:downloads) => non_neg_integer() | nil,
          optional(:proceeds) => Money.t() | nil,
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
          review_availability: Availability.t(),
          availability: Availability.t(),
          note: Metrics.text()
        }

  @doc "Combined series for the filters. Stub: no buckets, `availability.status: :no_source`."
  @spec series(Actor.t(), Filters.t()) :: result()
  def series(actor, filters) do
    %{
      filters: filters,
      financial?: financial?(actor),
      buckets: [],
      totals: %{downloads: nil, review_count: nil, avg_rating: nil, negative_reviews: nil},
      releases: [],
      review_availability: Availability.no_source(),
      availability: Availability.no_source(),
      note: note()
    }
  end

  @doc "The fixed correlation-is-not-causation note shown below combined charts."
  @spec note() :: Metrics.text()
  def note do
    %{
      de: "Ereignisse im selben Zeitraum – ein zeitlicher Zusammenhang ist kein Beleg für eine Ursache.",
      en: "Events in the same period – a coincidence in time is not evidence of a cause."
    }
  end

  # Stub-time check; the owner replaces it with `ReviewRelay.Sales.Access.financial?/1`.
  defp financial?(actor), do: is_map(actor) and Map.get(actor, :financial?) == true
end
