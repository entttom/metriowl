defmodule ReviewRelay.Sales.ReleaseImpact do
  @moduledoc """
  Before/after comparison around app releases. **Owner: intelligence agent (3). Consumer: UI agent (app detail,
  release table), `Sales.Insights` (kind `release_effect`, `rating_drop_after_release`).** Stub: no releases.

  ## Semantics

  For each release of the app (`ReleaseNote`, newest first, at most `:limit`) the window *before* is the
  `window_days` complete report days before the release day, *after* the `window_days` days from the release day
  (the release day itself is part of *after*; the day after Apple's rollout is unknowable, so it is not skipped –
  this is stated in the caveats). Both windows are compared weekday-aligned (whole weeks: `window_days` is rounded
  to a multiple of 7, default 14, allowed 7..28).

  Wording: figures "coincide with" a release; they are never attributed to it.

  ## Result entry (`t:impact/0`)

  * `release` – `%{version, platform, released_at, source}`
  * `before` / `after` – `Sales.Kpis.t/0` of the two windows (money keys only for financial actors)
  * `delta` – `Kpis.delta(after, before)`; `nil` when a window has no data
  * `reviews` – `%{before: review_stats, after: review_stats}` with `review_stats = %{count, avg_rating, negative}`
  * `ranges` – `%{before: {from, to}, after: {from, to}}`
  * `window_days` – the effective window
  * `confidence` – `:low | :medium | :high` via `Stats.classify_confidence/1` (small samples, incomplete days and
    overlapping releases lower it)
  * `caveats` – `[Sales.Insights.caveat/0]` with stable codes: `"short_baseline"`, `"incomplete_days"`,
    `"overlapping_release"` (another release inside either window), `"low_volume"`, `"no_analytics"`,
    `"window_not_complete"` (after-window not over yet), `"rollout_unknown"` (always present: store rollout time
    unknown), `"no_data"`

  Releases whose after-window is not complete yet are returned with `confidence: :low` and the caveat, never hidden.
  """

  alias ReviewRelay.Actor
  alias ReviewRelay.Sales.{Insights, Kpis}

  @type review_stats :: %{count: non_neg_integer() | nil, avg_rating: float() | nil, negative: non_neg_integer() | nil}

  @type impact :: %{
          release: %{
            version: String.t(),
            platform: String.t() | nil,
            released_at: DateTime.t() | nil,
            source: String.t() | nil
          },
          before: Kpis.t(),
          after: Kpis.t(),
          delta: Kpis.delta() | nil,
          reviews: %{before: review_stats(), after: review_stats()},
          ranges: %{before: {Date.t(), Date.t()}, after: {Date.t(), Date.t()}},
          window_days: pos_integer(),
          confidence: :low | :medium | :high,
          caveats: [Insights.caveat()]
        }

  @typedoc "`window_days` 7..28 (default 14), `limit` 1..50 (default 10), `today` the current Pacific day (tests)."
  @type opts :: [
          window_days: pos_integer(),
          limit: pos_integer(),
          today: Date.t(),
          country: String.t(),
          platform: String.t()
        ]

  @doc "Impacts of the app's recent releases. `[]` for an unknown/inaccessible app or without releases. Stub: `[]`."
  @spec compare(Actor.t(), String.t(), opts()) :: [impact()]
  def compare(_actor, _app_id, _opts \\ []), do: []
end
