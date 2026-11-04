defmodule ReviewRelay.Sales.InsightRules do
  @moduledoc """
  The detection rules of `ReviewRelay.Sales.Insights` as pure functions (no database, no clock): they get the daily
  series of one app and return candidates, so every rule can be tested with hand-made series. Owner: intelligence
  agent (3).

  ## Method (documented thresholds)

  All rules compare an *observation window* of the **last 7 report days** (`as_of - 6 .. as_of`) with the **28 days
  before it**. Days without data (not imported) are `nil`, never zero; a window with a missing observation day or
  fewer than 21 baseline days is not evaluated (`:skip`), so incomplete or recent days never produce an insight.

  * **Weekday-aware change** (`window_change/3`): the expected value of each observation day is the *median of the same
    weekday in the 4 preceding weeks* (`Stats.weekday_baseline/3`, at least 3 values). `expected` is their sum,
    `change = observed / expected - 1`. The noise is estimated robustly from the 28 baseline days: residual to the
    weekday median, `sigma = MAD / 0.6745` (mean absolute deviation if the MAD is 0), never below the counting-noise
    floor `sqrt(level)` (money: 5 % of the level). `z = (observed - expected) / (sigma * sqrt(7))`. A normal weekly
    rhythm (a strong Saturday, a weak Monday) therefore cancels out and is not reported.
  * **Eligibility**: baseline level (mean expected per day) of at least 20 downloads, 5 units sold or 10 currency
    units of proceeds per day, `|z| >= 2`, and a change of at least -25 % (drop) or +40 % (surge).
  * **Confidence**: `Stats.classify_confidence/1` (samples = baseline days with data, baseline level, `z`); two or more
    releases in or directly before the window lower it one level (one release is context: caveat and wording only).
  * **Severity**: drop - `critical` at -50 % or worse with `high` confidence, `warning` at -25 % with at least `medium`
    confidence, otherwise `info`; surge - `warning` at +75 % with at least `medium` confidence, otherwise `info`.
  * **Negative reviews** (1 and 2 stars): the last 7 days against the mean of the 4 preceding weekly sums
    (`lambda`); a rise needs at least 4 reviews, `obs - lambda >= 3` and the Poisson score
    `(obs - lambda) / sqrt(max(lambda, 1)) >= 2`.
  * **Conversion** (Analytics, first-time downloads per page view): two-proportion z-test of the last 7 days against
    the 28 days before; needs 300 page views in the window and 1 200 in the baseline, a relative fall of at least
    15 % and `z <= -2.5`.
  * **Rating after a release**: reviews of the same store in the days after a release against the same number of days
    before (at least 7 days after, at least 5 reviews on each side), a fall of at least 0.5 stars and a Welch score
    `<= -2`.

  Every candidate carries `evidence` (language-neutral parameters and the series snippet) and `caveats` (codes, see
  `ReviewRelay.Sales.Insights.caveat/1`).

  ## Stores

  A candidate belongs to one **store** (`store`: `"apple"`, `"google_play"`, or `"all"` for a combination of the
  stores; also `evidence["params"]["store"]`) because the stores define their measures differently: the download
  rules read Apple downloads, the same rule on Google Play reads daily **user installs** (`metric: "installs"`,
  install statistics) - never a sum of both. Conversion needs Apple impressions/page views and exists for Apple only.
  The money rule on `"all"` reads the customer billing (what customers paid, per currency) of the stores that have
  imported the same days; Apple proceeds have their own rule because Google reports none. Keys of Apple candidates
  keep their pre-Google form; other stores add their name (see `ReviewRelay.Sales.Insights.key/1`).
  """

  alias ReviewRelay.Sales.{ReleaseImpact, Rollup, Stats}

  @obs_days 7
  @base_days 28
  @min_base_days 21
  @drop -0.25
  @surge 0.40
  @min_z 2.0

  @type values :: %{Date.t() => number()}
  @type candidate :: map()

  @doc "Length of the observation window in days."
  def obs_days, do: @obs_days

  @doc "Observation dates for `as_of` (oldest first)."
  @spec obs_dates(Date.t()) :: [Date.t()]
  def obs_dates(as_of), do: Rollup.days(Date.add(as_of, -(@obs_days - 1)), as_of)

  @doc "Baseline dates for `as_of` (the 28 days before the observation window, oldest first)."
  @spec base_dates(Date.t()) :: [Date.t()]
  def base_dates(as_of),
    do: Rollup.days(Date.add(as_of, -(@obs_days + @base_days - 1)), Date.add(as_of, -@obs_days))

  # ------------------------------------------------------------------------------------------------ weekday change

  @doc """
  Weekday-aware change of the last 7 days (see the moduledoc). `values` maps dates to numbers; missing keys and `nil`
  mean "no data". `opts[:noise]` is `:count` (default, floor `sqrt(level)`) or `:money` (floor 5 % of the level).

      iex> as_of = ~D[2026-11-01]
      iex> values = for d <- Date.range(Date.add(as_of, -34), as_of), into: %{}, do: {d, if(Date.day_of_week(d) in [6, 7], do: 50, else: 100)}
      iex> {:ok, steady} = ReviewRelay.Sales.InsightRules.window_change(values, as_of)
      iex> steady.change
      0.0
      iex> dropped = Map.new(values, fn {d, v} -> {d, if(Date.compare(d, Date.add(as_of, -7)) == :gt, do: v / 2, else: v)} end)
      iex> {:ok, result} = ReviewRelay.Sales.InsightRules.window_change(dropped, as_of)
      iex> {Float.round(result.change, 3), result.z < -3}
      {-0.5, true}
      iex> ReviewRelay.Sales.InsightRules.window_change(%{}, as_of)
      :skip
  """
  @spec window_change(values(), Date.t(), keyword()) :: {:ok, map()} | :skip
  def window_change(values, as_of, opts \\ []) do
    obs = obs_dates(as_of)
    obs_values = Enum.map(obs, &Stats.to_float(Map.get(values, &1)))
    base_values = Enum.map(base_dates(as_of), &Stats.to_float(Map.get(values, &1)))

    medians =
      Enum.map(obs, fn day ->
        case Stats.weekday_baseline(values, day, weeks: 4, min_samples: 3) do
          {:ok, base} -> base.median
          _ -> nil
        end
      end)

    if Enum.any?(obs_values, &is_nil/1) or Enum.any?(medians, &is_nil/1) or
         length(Stats.floats(base_values)) < @min_base_days do
      :skip
    else
      {:ok, evaluate(obs, obs_values, medians, base_dates(as_of), values, Keyword.get(opts, :noise, :count))}
    end
  end

  defp evaluate(obs, obs_values, medians, base_dates, values, noise) do
    by_weekday = obs |> Enum.zip(medians) |> Map.new(fn {day, median} -> {Date.day_of_week(day), median} end)

    residuals =
      for day <- base_dates, value = Stats.to_float(Map.get(values, day)), not is_nil(value) do
        value - Map.fetch!(by_weekday, Date.day_of_week(day))
      end

    observed = Enum.sum(obs_values)
    expected = Enum.sum(medians)
    level = expected / @obs_days
    floor = if noise == :money, do: 0.05 * level, else: :math.sqrt(max(level, 1.0))
    sigma = max(scale(residuals), floor)
    sigma = if sigma <= 0.0, do: 1.0, else: sigma

    %{
      observed: observed,
      expected: expected,
      change: Stats.pct_change(observed, expected),
      z: (observed - expected) / (sigma * :math.sqrt(@obs_days)),
      level: level,
      sigma: sigma,
      samples: length(residuals),
      series:
        for {day, value, median} <- Enum.zip([obs, obs_values, medians]) do
          %{"date" => Date.to_iso8601(day), "value" => value, "baseline" => median}
        end
    }
  end

  defp scale([]), do: 0.0

  defp scale(residuals) do
    case Stats.mad(residuals) do
      mad when is_float(mad) and mad > 0.0 -> mad / 0.6745
      _ -> Enum.sum(Enum.map(residuals, &abs/1)) / length(residuals) * 1.2533
    end
  end

  @doc "Confidence of a weekday change (`:low | :medium | :high`)."
  @spec confidence(map(), number(), boolean()) :: Stats.confidence()
  def confidence(result, min_baseline, overlap?) do
    Stats.classify_confidence(%{
      samples: result.samples,
      baseline: result.level,
      z: result.z,
      complete?: true,
      overlap?: overlap?,
      min_baseline: min_baseline
    })
  end

  @doc "Severity of a change (`kind` is `:drop` or `:surge`), see the moduledoc."
  @spec severity(:drop | :surge, float(), Stats.confidence()) :: String.t()
  def severity(:drop, change, confidence) do
    cond do
      change <= -0.5 and confidence == :high -> "critical"
      change <= @drop and confidence != :low -> "warning"
      true -> "info"
    end
  end

  def severity(:surge, change, confidence) do
    if change >= 0.75 and confidence != :low, do: "warning", else: "info"
  end

  # ------------------------------------------------------------------------------------------------ sales rules

  @doc """
  Drop and surge candidates for one measure.

  `spec`: `%{metric, values, min_baseline, noise, drop_kind, surge_kind, financial, currency}`. `ctx`:
  `%{app_id, as_of, release: nil | %{version: v}}` (a release in or just before the window).
  """
  @spec change_candidates(map(), map()) :: [candidate()]
  def change_candidates(spec, ctx) do
    with {:ok, result} <- window_change(spec.values, ctx.as_of, noise: spec.noise),
         true <- result.level >= spec.min_baseline and abs(result.z) >= @min_z and not is_nil(result.change),
         direction when not is_nil(direction) <- direction(result.change) do
      confidence = confidence(result, spec.min_baseline, multi?(ctx.release))

      [
        %{
          kind: if(direction == :drop, do: spec.drop_kind, else: spec.surge_kind),
          metric: spec.metric,
          app_id: ctx.app_id,
          severity: severity(direction, result.change, confidence),
          confidence: confidence,
          period_start: List.first(obs_dates(ctx.as_of)),
          period_end: ctx.as_of,
          observed: result.observed,
          baseline: result.expected,
          change: result.change,
          currency: spec.currency,
          sample_size: if(spec.noise == :money, do: result.samples, else: round(result.observed)),
          financial: spec.financial,
          release_version: ctx.release && ctx.release.version,
          key_part: spec.currency || "",
          store: Map.get(ctx, :store, "apple"),
          caveats: caveats(result.level, spec.min_baseline, ctx.release),
          evidence: %{
            "method" => "weekday_median_residual",
            "params" => %{
              "store" => Map.get(ctx, :store, "apple"),
              "metric" => spec.metric,
              "observed" => result.observed,
              "baseline" => result.expected,
              "change" => result.change,
              "z" => result.z,
              "level" => result.level,
              "currency" => spec.currency,
              "window_days" => @obs_days,
              "baseline_days" => @base_days
            },
            "series" => result.series
          }
        }
      ]
    else
      _ -> []
    end
  end

  # A single release next to the window is context (caveat and wording); two or more cannot be told apart, which
  # lowers the confidence.
  defp multi?(%{count: count}) when is_integer(count) and count > 1, do: true
  defp multi?(_), do: false

  defp direction(change) when change <= @drop, do: :drop
  defp direction(change) when change >= @surge, do: :surge
  defp direction(_), do: nil

  defp caveats(level, min_baseline, release) do
    [
      "correlation",
      release && "overlapping_release",
      level < 2 * min_baseline && "low_volume"
    ]
    |> Enum.filter(& &1)
  end

  # ------------------------------------------------------------------------------------------------ reviews

  @doc """
  Rise of negative reviews (1 and 2 stars) in the last 7 days against the 4 preceding weekly sums. `daily` maps dates
  to the number of negative reviews (days without a review may be missing). `{:ok, %{observed, lambda, z, blocks}}` or
  `:skip` when there is no rise (or too little review data: fewer than 5 reviews in the 35 days).
  """
  @spec negative_rise(%{Date.t() => non_neg_integer()}, Date.t(), non_neg_integer()) :: {:ok, map()} | :skip
  def negative_rise(daily, as_of, total_reviews) do
    obs = obs_dates(as_of) |> Enum.map(&Map.get(daily, &1, 0)) |> Enum.sum()

    blocks =
      for k <- 1..4 do
        last = Date.add(as_of, -@obs_days * k)
        Enum.sum(Enum.map(Rollup.days(Date.add(last, -(@obs_days - 1)), last), &Map.get(daily, &1, 0)))
      end

    lambda = Enum.sum(blocks) / 4
    z = (obs - lambda) / :math.sqrt(max(lambda, 1.0))

    if total_reviews >= 5 and obs >= 4 and obs - lambda >= 3 and z >= @min_z,
      do: {:ok, %{observed: obs, lambda: lambda, z: z, blocks: blocks}},
      else: :skip
  end

  @doc """
  Mean rating before and after a release (Welch score). `before_stats`/`after_stats`: `%{n, sum, sum_sq}`.
  `{:ok, %{avg_before, avg_after, diff, z}}` or `:skip` when the data is too thin.
  """
  @spec rating_change(map(), map()) :: {:ok, map()} | :skip
  def rating_change(%{n: nb} = before_stats, %{n: na} = after_stats) when nb >= 5 and na >= 5 do
    avg_b = before_stats.sum / nb
    avg_a = after_stats.sum / na
    var_b = max(variance(before_stats), 0.25)
    var_a = max(variance(after_stats), 0.25)

    {:ok,
     %{
       avg_before: avg_b,
       avg_after: avg_a,
       diff: avg_a - avg_b,
       z: (avg_a - avg_b) / :math.sqrt(var_b / nb + var_a / na)
     }}
  end

  def rating_change(_before, _after), do: :skip

  defp variance(%{n: n, sum: sum, sum_sq: sum_sq}) when n > 1, do: (sum_sq - sum * sum / n) / (n - 1)
  defp variance(_), do: 0.0

  @doc "Sums review rows (`%{n, sum, sum_sq}`) of the days in `from..to`."
  @spec review_totals([map()], Date.t(), Date.t()) :: %{n: integer(), sum: integer(), sum_sq: integer()}
  def review_totals(rows, from, to) do
    rows
    |> Enum.filter(&(Date.compare(&1.day, from) != :lt and Date.compare(&1.day, to) != :gt))
    |> Enum.reduce(%{n: 0, sum: 0, sum_sq: 0}, fn row, acc ->
      %{n: acc.n + row.n, sum: acc.sum + row.sum, sum_sq: acc.sum_sq + row.sum_sq}
    end)
  end

  @doc """
  Rating drop after one release. `reviews`: review rows of the app and store; `release`: `%{version, day}`;
  `as_of`: newest complete day; `overlap?`: another release inside the windows. Returns a candidate list.
  """
  @spec rating_candidates(map(), [map()], Date.t(), boolean(), String.t()) :: [candidate()]
  def rating_candidates(release, reviews, as_of, overlap?, app_id) do
    days_after = min(14, Date.diff(as_of, release.day))
    after_range = {Date.add(release.day, 1), Date.add(release.day, days_after)}
    before_range = {Date.add(release.day, -days_after), Date.add(release.day, -1)}

    with true <- days_after >= 7,
         before_stats = review_totals(reviews, elem(before_range, 0), elem(before_range, 1)),
         after_stats = review_totals(reviews, elem(after_range, 0), elem(after_range, 1)),
         {:ok, r} <- rating_change(before_stats, after_stats),
         true <- r.diff <= -0.5 and r.z <= -@min_z do
      confidence =
        Stats.classify_confidence(%{
          samples: min(before_stats.n, after_stats.n),
          baseline: before_stats.n,
          z: r.z,
          complete?: days_after == 14,
          overlap?: overlap?,
          min_baseline: 5
        })

      severity =
        cond do
          r.diff <= -1.0 and confidence != :low -> "critical"
          confidence != :low -> "warning"
          true -> "info"
        end

      [
        %{
          kind: "rating_drop_after_release",
          metric: "avg_rating",
          app_id: app_id,
          severity: severity,
          confidence: confidence,
          period_start: elem(after_range, 0),
          period_end: elem(after_range, 1),
          observed: r.avg_after,
          baseline: r.avg_before,
          change: Stats.pct_change(r.avg_after, r.avg_before),
          currency: nil,
          sample_size: after_stats.n,
          financial: false,
          release_version: release.version,
          key_part: "#{release.version}|#{release.source}",
          store: store_of_source(release.source),
          caveats:
            ["correlation", overlap? && "overlapping_release", days_after < 14 && "window_not_complete"]
            |> Enum.filter(& &1),
          evidence: %{
            "params" => %{
              "metric" => "avg_rating",
              "release_version" => release.version,
              "store" => store_of_source(release.source),
              "review_source" => release.source,
              "avg_before" => r.avg_before,
              "avg_after" => r.avg_after,
              "n_before" => before_stats.n,
              "n_after" => after_stats.n,
              "z" => r.z,
              "window_days" => days_after
            },
            "reviews" => %{"before" => before_stats, "after" => after_stats}
          }
        }
      ]
    else
      _ -> []
    end
  end

  # ------------------------------------------------------------------------------------------------ conversion

  @doc """
  Conversion decline (first-time downloads per page view) from daily Analytics maps
  (`%{Date => %{page_view: n, first_time_download: n}}`). Returns a candidate list.
  """
  @spec conversion_candidates(map(), Date.t(), String.t(), non_neg_integer() | nil) :: [candidate()]
  def conversion_candidates(eng_daily, as_of, app_id, sales_downloads_change) do
    obs = sum_eng(eng_daily, obs_dates(as_of))
    base = sum_eng(eng_daily, base_dates(as_of))
    base_days = Enum.count(base_dates(as_of), &Map.has_key?(eng_daily, &1))
    obs_complete? = Enum.all?(obs_dates(as_of), &Map.has_key?(eng_daily, &1))

    with true <- obs_complete? and base_days >= @min_base_days and obs.pv >= 300 and base.pv >= 1200,
         p_obs = min(obs.dl / obs.pv, 1.0),
         p_base = min(base.dl / base.pv, 1.0),
         true <- p_base > 0.0,
         change = p_obs / p_base - 1,
         z = two_proportion_z(p_obs, obs.pv, p_base, base.pv),
         true <- change <= -0.15 and z <= -2.5 do
      confidence =
        Stats.classify_confidence(%{
          samples: base_days,
          baseline: base.pv / @base_days,
          z: z,
          complete?: true,
          min_baseline: 10
        })

      growing? = is_number(sales_downloads_change) and sales_downloads_change >= 0.05
      severity = if growing? and confidence != :low, do: "warning", else: "info"

      [
        %{
          kind: "conversion_decline",
          metric: "download_rate",
          app_id: app_id,
          severity: severity,
          confidence: confidence,
          period_start: List.first(obs_dates(as_of)),
          period_end: as_of,
          observed: p_obs,
          baseline: p_base,
          change: change,
          currency: nil,
          sample_size: obs.pv,
          financial: false,
          release_version: nil,
          key_part: "",
          store: "apple",
          caveats: ["correlation", "analytics_counts"],
          evidence: %{
            "params" => %{
              "store" => "apple",
              "metric" => "download_rate",
              "rate_obs" => p_obs,
              "rate_base" => p_base,
              "page_views_obs" => obs.pv,
              "page_views_base" => base.pv,
              "downloads_growing" => growing?,
              "downloads_change" => sales_downloads_change,
              "z" => z
            }
          }
        }
      ]
    else
      _ -> []
    end
  end

  defp sum_eng(eng_daily, dates) do
    Enum.reduce(dates, %{pv: 0, dl: 0}, fn day, acc ->
      case Map.get(eng_daily, day) do
        nil -> acc
        eng -> %{pv: acc.pv + Map.get(eng, :page_view, 0), dl: acc.dl + Map.get(eng, :first_time_download, 0)}
      end
    end)
  end

  defp two_proportion_z(p1, n1, p2, n2) do
    pooled = (p1 * n1 + p2 * n2) / (n1 + n2)
    se = :math.sqrt(max(pooled * (1 - pooled) * (1 / n1 + 1 / n2), 1.0e-12))
    (p1 - p2) / se
  end

  # ------------------------------------------------------------------------------------------------ combinations

  @doc """
  Proceeds up while negative reviews rise (financial). `res` is the `window_change/3` result of the proceeds in
  `currency`; `neg` the `negative_rise/3` result. Needs a rise of at least 10 % with `z >= 1.5` on a level of at least
  10 currency units per day. Confidence is the lower of the two parts. Returns a candidate list.
  """
  @spec revenue_review_candidates(map(), String.t(), map(), map()) :: [candidate()]
  def revenue_review_candidates(res, currency, neg, ctx) do
    if res.level >= 10 and not is_nil(res.change) and res.change >= 0.10 and res.z >= 1.5 do
      confidence = combined_confidence(res, neg, 10, ctx.release)

      [
        combo_candidate("revenue_up_negative_reviews_up", "proceeds", res, neg, ctx, %{
          confidence: confidence,
          severity: if(confidence == :low, do: "info", else: "warning"),
          currency: currency,
          financial: true,
          key_part: currency,
          params: %{"currency" => currency}
        })
      ]
    else
      []
    end
  end

  @doc """
  Negative reviews rise while sales fall (not financial). `metric` is `"units_sold"` or `"downloads"`. A fall of at
  least 15 % with `z <= -2`. Returns a candidate list.
  """
  @spec sales_down_review_candidates(map(), String.t(), number(), map(), map()) :: [candidate()]
  def sales_down_review_candidates(res, metric, min_baseline, neg, ctx) do
    if res.level >= min_baseline and not is_nil(res.change) and res.change <= -0.15 and res.z <= -@min_z do
      confidence = combined_confidence(res, neg, min_baseline, ctx.release)

      severity =
        cond do
          res.change <= -0.4 and confidence == :high -> "critical"
          confidence != :low -> "warning"
          true -> "info"
        end

      [
        combo_candidate("negative_reviews_sales_down", metric, res, neg, ctx, %{
          confidence: confidence,
          severity: severity,
          currency: nil,
          financial: false,
          key_part: metric,
          params: %{"sales_metric" => metric}
        })
      ]
    else
      []
    end
  end

  defp combined_confidence(res, neg, min_baseline, release) do
    sales = confidence(res, min_baseline, multi?(release))

    reviews =
      Stats.classify_confidence(%{samples: 4, baseline: max(neg.lambda, 1.0), z: neg.z, min_baseline: 1})

    if Stats.confidence_rank(sales) <= Stats.confidence_rank(reviews), do: sales, else: reviews
  end

  defp combo_candidate(kind, metric, res, neg, ctx, extra) do
    %{
      kind: kind,
      metric: metric,
      app_id: ctx.app_id,
      severity: extra.severity,
      confidence: extra.confidence,
      period_start: List.first(obs_dates(ctx.as_of)),
      period_end: ctx.as_of,
      observed: res.observed,
      baseline: res.expected,
      change: res.change,
      currency: extra.currency,
      sample_size: neg.observed,
      financial: extra.financial,
      release_version: ctx.release && ctx.release.version,
      key_part: extra.key_part,
      store: Map.get(ctx, :store, "apple"),
      caveats: ["correlation", ctx.release && "overlapping_release", "low_volume"] |> Enum.filter(& &1),
      evidence: %{
        "params" =>
          Map.merge(extra.params, %{
            "store" => Map.get(ctx, :store, "apple"),
            "metric" => metric,
            "observed" => res.observed,
            "baseline" => res.expected,
            "change" => res.change,
            "z" => res.z,
            "negative_obs" => neg.observed,
            "negative_base" => neg.lambda,
            "negative_z" => neg.z,
            "window_days" => @obs_days
          }),
        "series" => res.series
      }
    }
  end

  # ------------------------------------------------------------------------------------------------ release effect

  @doc """
  Candidate for a release effect from a `ReleaseImpact` entry (confidence at least medium, |change| >= 20 %): the
  downloads of an App Store release, the user installs of a Google Play release (`impact.primary_metric`).
  """
  @spec release_candidates(ReleaseImpact.impact()) :: [candidate()]
  def release_candidates(%{store: store, primary_metric: metric, delta: %{} = delta} = impact)
      when store in ["apple", "google_play"] do
    pct = get_in(delta, [metric, :pct])
    code_ok? = Enum.all?(impact.caveats, &(&1.code not in ["window_not_complete", "no_data"]))

    if is_float(pct) and abs(pct) >= 0.20 and impact.confidence in [:medium, :high] and code_ok? do
      name = Atom.to_string(metric)
      observed = Map.get(impact.after, metric)
      baseline = Map.get(impact.before, metric)

      [
        %{
          kind: "release_effect",
          metric: name,
          app_id: impact.app_id,
          severity: if(pct <= -0.25, do: "warning", else: "info"),
          confidence: impact.confidence,
          period_start: elem(impact.ranges.after, 0),
          period_end: elem(impact.ranges.after, 1),
          observed: observed,
          baseline: baseline,
          change: pct,
          currency: nil,
          sample_size: observed,
          financial: false,
          release_version: impact.release.version,
          key_part: if(store == "apple", do: impact.release.version, else: "#{impact.release.version}|#{store}"),
          store: store,
          caveats: ["correlation" | Enum.map(impact.caveats, & &1.code)] |> Enum.uniq(),
          evidence: %{
            "params" => %{
              "store" => store,
              "metric" => name,
              "release_version" => impact.release.version,
              "release_platform" => impact.release.platform,
              "observed" => observed,
              "baseline" => baseline,
              "change" => pct,
              "window_days" => impact.window_days,
              "z" => impact.z,
              "units_change" => delta |> Map.get(:units_sold) |> then(&(&1 && &1.pct))
            },
            "release" => %{
              "version" => impact.release.version,
              "day" => Date.to_iso8601(impact.release_day),
              "ranges" => %{
                "before" => Enum.map(Tuple.to_list(impact.ranges.before), &Date.to_iso8601/1),
                "after" => Enum.map(Tuple.to_list(impact.ranges.after), &Date.to_iso8601/1)
              }
            },
            "reviews" => impact.reviews
          }
        }
      ]
    else
      []
    end
  end

  def release_candidates(_impact), do: []

  @doc "The store (`\"apple\"` / `\"google_play\"`) of a release or review source (`\"app_store\"` / `\"google_play\"`)."
  @spec store_of_source(String.t() | nil) :: String.t() | nil
  def store_of_source("app_store"), do: "apple"
  def store_of_source("google_play"), do: "google_play"
  def store_of_source(_), do: nil
end
