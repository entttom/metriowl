defmodule ReviewRelay.Sales.ReleaseImpact do
  @moduledoc """
  Before/after comparison around app releases. **Owner: intelligence agent (3). Consumer: UI agent (app detail,
  release table), `Sales.Insights` (kind `release_effect`).**

  ## Semantics

  For each release of the app (`ReleaseNote`, newest first, at most `:limit`) the window *before* is the
  `window_days` report days before the release day, *after* the `window_days` days following it. **The release day
  itself belongs to neither window** (the store rollout time is unknown, so the day is mixed). Both windows are whole
  weeks (`window_days` is rounded to a multiple of 7, default 14, allowed 7..28), so each weekday occurs equally often
  in both: the weekly rhythm cancels out, holidays, promotions and seasons do not (caveat `"seasonality"`).

  Release days are Pacific days of `ReleaseNote.released_at`. A release belongs to **one store** (`source` `"app_store"`
  or `"google_play"`, exposed as `store` `"apple"` / `"google_play"`); its windows read the figures of that store only
  (`Metrics.restrict/2`), never a mix: for an App Store release `downloads`, for a Google Play release `installs`
  (install statistics, user installs) is the primary measure (`primary_metric`), which drives the test statistic and
  the confidence. The release platform (`IOS`, `ANDROID` ...) is shown with the release; Apple figures are those of the
  whole Apple app (analytics rows have no platform, so they cannot be attributed to one). For other sources
  `before`/`after` carry `nil` sales figures and the caveat `"no_data"`; the review statistics (same store) are still
  filled.

  Wording: figures "coincide with" a release; they are never attributed to it.

  ## Result entry (`t:impact/0`)

  * `release` – `%{version, platform, released_at, source}`; `store` – `"apple"` | `"google_play"` | `nil`;
    `primary_metric` – `:downloads` (Apple) or `:installs` (Google Play)
  * `before` / `after` – `Sales.Kpis.t/0` of the two windows (money keys only for financial actors)
  * `delta` – `Kpis.delta(after, before)`; `nil` when a window has no data
  * `reviews` – `%{before: review_stats, after: review_stats}` with `review_stats = %{count, avg_rating, negative}`
    (`count` is `nil` when no review has been synced at all)
  * `ranges` – `%{before: {from, to}, after: {from, to}}`
  * `window_days` – the effective window
  * `confidence` – `:low | :medium | :high` via `Stats.classify_confidence/1` (samples = comparable days, baseline =
    median daily downloads before, z = `effect_z/2`, incomplete days and overlapping releases lower it; a window that
    is not over yet or without sales data is always `:low`)
  * `caveats` – `[Sales.Insights.caveat/0]` with stable codes: `"short_baseline"`, `"incomplete_days"`,
    `"overlapping_release"` (another release inside either window), `"low_volume"`, `"no_analytics"`,
    `"window_not_complete"` (after-window not over yet), `"rollout_unknown"` and `"seasonality"` (always present),
    `"no_data"`
  * additions: `app_id`, `release_day` (`Date`), `z` (`float | nil`, the test statistic of the downloads effect)

  Releases whose after-window is not complete yet are returned with `confidence: :low` and the caveat, never hidden.
  """

  alias ReviewRelay.Actor
  alias ReviewRelay.Sales.{Filters, Insights, Kpis, Metrics, Query, Rollup, Stats}

  @type review_stats :: %{count: non_neg_integer() | nil, avg_rating: float() | nil, negative: non_neg_integer() | nil}

  @type impact :: %{
          release: %{
            version: String.t(),
            platform: String.t() | nil,
            released_at: DateTime.t() | nil,
            source: String.t() | nil
          },
          app_id: String.t(),
          store: String.t() | nil,
          primary_metric: :downloads | :installs,
          release_day: Date.t(),
          before: Kpis.t(),
          after: Kpis.t(),
          delta: Kpis.delta() | nil,
          reviews: %{before: review_stats(), after: review_stats()},
          ranges: %{before: {Date.t(), Date.t()}, after: {Date.t(), Date.t()}},
          window_days: pos_integer(),
          confidence: :low | :medium | :high,
          z: float() | nil,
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

  @min_baseline 20

  @doc "Impacts of the app's recent releases. `[]` for an unknown/inaccessible app or without releases."
  @spec compare(Actor.t(), String.t(), opts()) :: [impact()]
  def compare(actor, app_id, opts \\ []) do
    with %{} = ctx <- Query.ctx(actor, opts),
         %{} = q <- Query.params(ctx, %{app_ids: [app_id], country: opts[:country], platform: opts[:platform]}) do
      window = window_days(opts[:window_days])
      limit = opts |> Keyword.get(:limit, 10) |> max(1) |> min(50)
      latest = Filters.latest_report_day(ctx.today)

      all = Query.run(ctx, fn -> Query.releases(ctx, q.apps, Date.add(latest, -1825), latest) end)
      releases = Enum.take(all, limit)
      if releases == [], do: [], else: build(ctx, q, app_id, releases, all, window, latest)
    else
      _ -> []
    end
  end

  @doc "Rounds a requested window to a multiple of 7 in 7..28 (default 14)."
  @spec window_days(term()) :: 7 | 14 | 21 | 28
  def window_days(days) when is_integer(days), do: (days / 7) |> round() |> max(1) |> min(4) |> Kernel.*(7)
  def window_days(_), do: 14

  defp build(ctx, q, app_id, releases, all, window, latest) do
    days = Enum.map(releases, &Filters.pacific_date(&1.released_at))
    from = Date.add(Enum.min(days, Date), -window)
    to = Rollup.min_date(Date.add(Enum.max(days, Date), window), latest)
    data = Metrics.load(ctx, q, {from, to}, nil)

    sources = releases |> Enum.map(& &1.source) |> Enum.uniq()
    store_data = Map.new(["apple", "google_play"], &{&1, Metrics.restrict(data, &1)})

    {review_total, reviews} =
      Query.run(ctx, fn ->
        {Query.reviews_until(ctx, q.apps, to), Map.new(sources, &{&1, Query.review_rows(ctx, q.apps, from, to, &1)})}
      end)

    Enum.map(releases, fn release ->
      impact(%{
        ctx: ctx,
        data: data,
        store_data: store_data,
        app_id: app_id,
        release: release,
        all: all,
        window: window,
        latest: latest,
        reviews: Map.get(reviews, release.source, []),
        review_data?: review_total > 0
      })
    end)
  end

  defp impact(%{release: release, window: window, latest: latest} = c) do
    day = Filters.pacific_date(release.released_at)
    before_range = {Date.add(day, -window), Date.add(day, -1)}
    after_range = {Date.add(day, 1), Date.add(day, window)}
    store = store_of(release.source)
    metric = if store == "google_play", do: :installs, else: :downloads
    sales? = not is_nil(store)
    data = if store, do: Map.fetch!(c.store_data, store), else: c.data

    before = window_stats(data, before_range, c.ctx.financial?, store)
    aft = window_stats(data, after_range, c.ctx.financial?, store)
    over? = Date.compare(elem(after_range, 1), latest) != :gt
    overlap? = overlapping?(c.all, release, {elem(before_range, 0), elem(after_range, 1)})
    has_data? = sales? and not Rollup.empty_kpis?(before.kpis) and not Rollup.empty_kpis?(aft.kpis)
    z = effect_z(before.daily, aft.daily)

    complete? = over? and before.covered == window and aft.covered == window

    confidence =
      if has_data? and over?,
        do:
          Stats.classify_confidence(%{
            samples: min(count_values(before.daily), count_values(aft.daily)),
            baseline: Stats.median(before.daily),
            z: z,
            complete?: complete?,
            overlap?: overlap?,
            min_baseline: @min_baseline
          }),
        else: :low

    caveats =
      caveat_list(%{
        sales?: sales?,
        has_data?: has_data?,
        over?: over?,
        overlap?: overlap?,
        store: store,
        before: before,
        after: aft,
        window: window
      })

    %{
      release: Map.take(release, [:version, :platform, :released_at, :source]),
      app_id: c.app_id,
      store: store,
      primary_metric: metric,
      release_day: day,
      before: before.kpis,
      after: aft.kpis,
      delta: if(has_data?, do: Kpis.delta(aft.kpis, before.kpis)),
      reviews: %{
        before: review_stats(c.reviews, before_range, c.review_data?),
        after: review_stats(c.reviews, after_range, c.review_data?)
      },
      ranges: %{before: before_range, after: after_range},
      window_days: window,
      confidence: confidence,
      z: z,
      caveats: caveats
    }
  end

  # The caveats of one impact entry, in the order they are shown.
  defp caveat_list(c) do
    [
      c.sales? and c.has_data? and c.before.covered < c.window and {"short_baseline", true},
      c.has_data? and c.over? and (c.before.covered < c.window or c.after.covered < c.window) and
        {"incomplete_days", true},
      c.overlap? and {"overlapping_release", true},
      c.has_data? and (Stats.median(c.before.daily) || 0) < @min_baseline and {"low_volume", true},
      c.has_data? and c.store == "apple" and not (c.before.eng? or c.after.eng?) and {"no_analytics", true},
      not c.over? and {"window_not_complete", true},
      {"rollout_unknown", true},
      {"seasonality", true},
      not c.has_data? and {"no_data", true}
    ]
    |> Enum.filter(& &1)
    |> Enum.map(fn {code, true} -> Insights.caveat(code) end)
  end

  defp store_of("app_store"), do: "apple"
  defp store_of("google_play"), do: "google_play"
  defp store_of(_), do: nil

  defp window_stats(_data, _range, financial?, nil) do
    %{kpis: Rollup.kpis(nil, nil, financial?), covered: 0, daily: [], eng?: false}
  end

  # Google Play: the daily series is the user installs of the install statistics (`nil` without a row for the day).
  defp window_stats(data, {from, to}, financial?, "google_play") do
    days = Rollup.days(from, to)
    acc = days |> Enum.map(&Map.get(data.sales_by_day, &1)) |> Rollup.merge_all()
    eng = days |> Enum.map(&Map.get(data.eng_by_day, &1)) |> Rollup.merge_eng()
    daily = Enum.map(days, fn day -> data.eng_by_day |> Map.get(day, %{}) |> Map.get(:install_user) end)

    %{
      kpis: Rollup.kpis(acc, eng, financial?),
      covered: Enum.count(days, &MapSet.member?(data.covered, &1)),
      daily: daily,
      eng?: not is_nil(eng)
    }
  end

  defp window_stats(data, {from, to}, financial?, "apple") do
    days = Rollup.days(from, to)
    accs = Enum.map(days, &Map.get(data.sales_by_day, &1))
    eng = days |> Enum.map(&Map.get(data.eng_by_day, &1)) |> Rollup.merge_eng()
    acc = Rollup.merge_all(accs)

    daily =
      Enum.zip_with(days, accs, fn day, acc ->
        cond do
          acc -> acc.first + acc.re
          MapSet.member?(data.covered, day) -> 0
          true -> nil
        end
      end)

    %{
      kpis: Rollup.kpis(acc, eng, financial?),
      covered: Enum.count(days, &MapSet.member?(data.covered, &1)),
      daily: daily,
      eng?: not is_nil(eng)
    }
  end

  defp count_values(list), do: list |> Enum.reject(&is_nil/1) |> length()

  defp overlapping?(all, release, {from, to}) do
    Enum.any?(all, fn other ->
      day = Filters.pacific_date(other.released_at)
      other.version != release.version and Date.compare(day, from) != :lt and Date.compare(day, to) != :gt
    end)
  end

  defp review_stats(_rows, _range, false), do: %{count: nil, avg_rating: nil, negative: nil}

  defp review_stats(rows, {from, to}, true) do
    in_window = Enum.filter(rows, &(Date.compare(&1.day, from) != :lt and Date.compare(&1.day, to) != :gt))
    count = in_window |> Enum.map(& &1.n) |> Enum.sum()

    %{
      count: count,
      avg_rating: Stats.ratio(in_window |> Enum.map(& &1.sum) |> Enum.sum(), count),
      negative: in_window |> Enum.map(& &1.negative) |> Enum.sum()
    }
  end

  @doc """
  Test statistic for the change of the mean daily value between two equally long windows of whole weeks (lists of
  daily values, `nil` for days without data, oldest first).

  The day-to-day noise is estimated from same-weekday differences inside the *before* window (week over week, so the
  weekly rhythm does not inflate it): `sigma = scale(diffs) / sqrt(2)` with the robust scale `MAD / 0.6745` (mean
  absolute deviation when the MAD is 0). For windows shorter than two weeks the plain standard deviation of the before
  window is used (conservative). A counting-noise floor `sqrt(level)` keeps the statistic finite for constant series.
  `z = (mean(after) - mean(before)) / (sigma * sqrt(2 / n))`; `nil` when a window has no values.

      iex> before = List.duplicate(100, 14)
      iex> z = ReviewRelay.Sales.ReleaseImpact.effect_z(before, List.duplicate(150, 14))
      iex> z > 3.5
      true
      iex> ReviewRelay.Sales.ReleaseImpact.effect_z([], [1])
      nil
  """
  @spec effect_z([number() | nil], [number() | nil]) :: float() | nil
  def effect_z(before, aft) do
    b = Stats.floats(before)
    a = Stats.floats(aft)

    if b == [] or a == [] do
      nil
    else
      mean_b = Stats.mean(b)
      sigma = max(noise(before) || 0.0, :math.sqrt(max(mean_b, 1.0)))
      n = min(length(b), length(a))
      (Stats.mean(a) - mean_b) / (sigma * :math.sqrt(2 / n))
    end
  end

  defp noise(before) do
    diffs =
      before
      |> Enum.zip(Enum.drop(before, 7))
      |> Enum.flat_map(fn
        {x, y} when is_number(x) and is_number(y) -> [y - x]
        _ -> []
      end)

    case diffs do
      [_, _, _, _ | _] -> robust_scale(diffs) / :math.sqrt(2)
      _ -> Stats.stddev(before)
    end
  end

  defp robust_scale(values) do
    case Stats.mad(values) do
      mad when is_float(mad) and mad > 0.0 -> mad / 0.6745
      _ -> (values |> Enum.map(&abs/1) |> Enum.sum()) / length(values) * 1.2533
    end
  end
end
