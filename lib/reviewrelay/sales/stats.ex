defmodule ReviewRelay.Sales.Stats do
  @moduledoc """
  Pure statistics helpers shared by `Sales.Metrics`, `Sales.Insights`, `Sales.ReleaseImpact`, `Sales.Reports` and the
  alert rules. Owner: intelligence agent (`docs/inventory/sales.md`); fully implemented, no database, no clock.

  ## Conventions

  * Inputs are numbers, `Decimal`s or `nil`. **`nil` means "no data" and is ignored** by the aggregate functions
    (a missing day is not a zero day – see the hard product rules). Aggregates of an empty list are `nil`, never `0`.
  * Results are plain floats (or `nil`); money must be converted with `to_float/1` only for statistics, never to
    display or store amounts (use `ReviewRelay.Sales.Money` for that).
  * A *ratio* is a fraction (`0.1` = +10 %), the same convention as `ReviewRelayWeb.Format.change/2` and `pct/3`.
    `pct_change/2` therefore returns a **ratio**, not percentage points.

  ## Guards against over-interpreting small samples

  * `weekday_baseline/3` needs at least `:min_samples` comparable days (default 3) and returns
    `{:error, :insufficient_data}` otherwise – no baseline is better than a wrong one.
  * `robust_z/3` returns `nil` below `:min_samples` baseline values (default 5).
  * `classify_confidence/1` lowers the confidence for small samples, small volumes, weak deviations and incomplete
    days; insights must carry the resulting `:low | :medium | :high` and may be suppressed at `:low`.
  """

  @type number_like :: number() | Decimal.t() | nil
  @type confidence :: :low | :medium | :high

  @typedoc """
  Baseline of a metric: the values of the same weekday in the preceding weeks.

  * `samples` – the values used (oldest first), `n` – their count, `weeks` – the number of weeks looked back
  * `mean`, `median`, `mad` (median absolute deviation, unscaled), `stddev` (sample standard deviation, `nil` for n < 2)
  * `dates` – the dates the samples come from
  """
  @type baseline :: %{
          samples: [float()],
          dates: [Date.t()],
          n: non_neg_integer(),
          weeks: pos_integer(),
          mean: float(),
          median: float(),
          mad: float(),
          stddev: float() | nil
        }

  @default_min_samples 3
  @default_z_min_samples 5
  # Consistency constant: makes the MAD comparable with a standard deviation of a normal distribution.
  @mad_z_factor 0.6745
  # Fallback factor (Iglewicz and Hoaglin) when the MAD is 0 but the mean absolute deviation is not.
  @mean_ad_z_factor 1.253314

  # ------------------------------------------------------------------------------------------------ conversion

  @doc """
  Converts a number, `Decimal` or numeric string to a float; `nil` and anything else give `nil`.

      iex> ReviewRelay.Sales.Stats.to_float(3)
      3.0
      iex> ReviewRelay.Sales.Stats.to_float(Decimal.new("2.5"))
      2.5
      iex> ReviewRelay.Sales.Stats.to_float(nil)
      nil
  """
  @spec to_float(term()) :: float() | nil
  def to_float(value) when is_integer(value), do: value * 1.0
  def to_float(value) when is_float(value), do: value
  def to_float(%Decimal{} = value), do: Decimal.to_float(value)

  def to_float(value) when is_binary(value) do
    case Float.parse(value) do
      {float, ""} -> float
      _ -> nil
    end
  end

  def to_float(_), do: nil

  @doc "Floats of all usable (non-`nil`, numeric) values of a list."
  @spec floats([number_like()]) :: [float()]
  def floats(values) when is_list(values), do: Enum.flat_map(values, &List.wrap(to_float(&1)))

  # ------------------------------------------------------------------------------------------------ aggregates

  @doc """
  Arithmetic mean; `nil` values are ignored, `nil` for no values.

      iex> ReviewRelay.Sales.Stats.mean([1, 2, 3, nil])
      2.0
      iex> ReviewRelay.Sales.Stats.mean([])
      nil
  """
  @spec mean([number_like()]) :: float() | nil
  def mean(values) do
    case floats(values) do
      [] -> nil
      list -> Enum.sum(list) / length(list)
    end
  end

  @doc """
  Median (average of the two middle values for an even count).

      iex> ReviewRelay.Sales.Stats.median([3, 1, 2])
      2.0
      iex> ReviewRelay.Sales.Stats.median([4, 1, 3, 2])
      2.5
      iex> ReviewRelay.Sales.Stats.median([nil])
      nil
  """
  @spec median([number_like()]) :: float() | nil
  def median(values) do
    case values |> floats() |> Enum.sort() do
      [] -> nil
      sorted -> middle(sorted)
    end
  end

  defp middle(sorted) do
    count = length(sorted)
    half = div(count, 2)

    if rem(count, 2) == 1,
      do: Enum.at(sorted, half),
      else: (Enum.at(sorted, half - 1) + Enum.at(sorted, half)) / 2
  end

  @doc """
  Median absolute deviation (unscaled): the median of `|x - median(x)|`.

      iex> ReviewRelay.Sales.Stats.mad([1, 1, 2, 2, 4, 6, 9])
      1.0
      iex> ReviewRelay.Sales.Stats.mad([])
      nil
  """
  @spec mad([number_like()]) :: float() | nil
  def mad(values) do
    list = floats(values)

    case median(list) do
      nil -> nil
      center -> list |> Enum.map(&abs(&1 - center)) |> median()
    end
  end

  @doc """
  Standard deviation. Sample deviation (divisor n - 1) by default, `population: true` for divisor n.
  `nil` for no values, and for a single value unless `population: true`.

      iex> ReviewRelay.Sales.Stats.stddev([2, 4, 4, 4, 5, 5, 7, 9], population: true)
      2.0
      iex> ReviewRelay.Sales.Stats.stddev([5])
      nil
  """
  @spec stddev([number_like()], keyword()) :: float() | nil
  def stddev(values, opts \\ []) do
    list = floats(values)
    count = length(list)
    divisor = if opts[:population], do: count, else: count - 1

    if count == 0 or divisor <= 0 do
      nil
    else
      center = Enum.sum(list) / count
      :math.sqrt(Enum.sum(Enum.map(list, &((&1 - center) * (&1 - center)))) / divisor)
    end
  end

  # ------------------------------------------------------------------------------------------------ ratios, changes

  @doc """
  Nil-safe division: `nil` when a side is missing or the denominator is 0.

      iex> ReviewRelay.Sales.Stats.ratio(1, 4)
      0.25
      iex> ReviewRelay.Sales.Stats.ratio(1, 0)
      nil
      iex> ReviewRelay.Sales.Stats.ratio(nil, 4)
      nil
  """
  @spec ratio(number_like(), number_like()) :: float() | nil
  def ratio(numerator, denominator) do
    with n when is_float(n) <- to_float(numerator),
         d when is_float(d) and d != 0.0 <- to_float(denominator) do
      n / d
    else
      _ -> nil
    end
  end

  @doc """
  Relative change as a **ratio** (`0.1` = +10 %), computed against `abs(previous)`. `nil` when a side is missing or
  `previous` is 0 (a change from nothing is not a percentage).

      iex> ReviewRelay.Sales.Stats.pct_change(110, 100)
      0.1
      iex> ReviewRelay.Sales.Stats.pct_change(50, 100)
      -0.5
      iex> ReviewRelay.Sales.Stats.pct_change(5, 0)
      nil
      iex> ReviewRelay.Sales.Stats.pct_change(nil, 10)
      nil
  """
  @spec pct_change(number_like(), number_like()) :: float() | nil
  def pct_change(current, previous) do
    with c when is_float(c) <- to_float(current),
         p when is_float(p) and p != 0.0 <- to_float(previous) do
      (c - p) / abs(p)
    else
      _ -> nil
    end
  end

  @doc """
  Absolute difference `current - previous`; `nil` when a side is missing. Integers stay integers.

      iex> ReviewRelay.Sales.Stats.abs_change(7, 5)
      2
      iex> ReviewRelay.Sales.Stats.abs_change(7, nil)
      nil
  """
  @spec abs_change(number_like(), number_like()) :: number() | Decimal.t() | nil
  def abs_change(%Decimal{} = current, %Decimal{} = previous), do: Decimal.sub(current, previous)
  def abs_change(current, previous) when is_number(current) and is_number(previous), do: current - previous
  def abs_change(_, _), do: nil

  # ------------------------------------------------------------------------------------------------ outliers

  @doc """
  Robust z-score of `value` against a baseline list (modified z-score, Iglewicz and Hoaglin):
  `0.6745 * (value - median) / MAD`. When the MAD is 0 the mean absolute deviation is used
  (`(value - median) / (1.253314 * meanAD)`); when that is 0 as well, the score is `0.0` for a value equal to the
  median and `nil` otherwise (no spread to compare with).

  `nil` as well when `value` is missing or the baseline has fewer than `:min_samples` values (default 5).

      iex> ReviewRelay.Sales.Stats.robust_z(2, [1, 1, 2, 2, 4, 6, 9])
      0.0
      iex> ReviewRelay.Sales.Stats.robust_z(2, [1, 2])
      nil
  """
  @spec robust_z(number_like(), [number_like()], keyword()) :: float() | nil
  def robust_z(value, baseline, opts \\ []) do
    list = floats(baseline)
    min = Keyword.get(opts, :min_samples, @default_z_min_samples)
    x = to_float(value)

    if is_nil(x) or length(list) < max(min, 1), do: nil, else: score(x, list)
  end

  defp score(x, list) do
    center = median(list)
    spread = mad(list)
    diff = x - center

    cond do
      spread > 0.0 -> @mad_z_factor * diff / spread
      mean_ad(list, center) > 0.0 -> diff / (@mean_ad_z_factor * mean_ad(list, center))
      diff == 0.0 -> 0.0
      true -> nil
    end
  end

  defp mean_ad(list, center), do: Enum.sum(Enum.map(list, &abs(&1 - center))) / length(list)

  # ------------------------------------------------------------------------------------------------ baselines

  @doc """
  Weekday-aware baseline for `date`: the values of the same weekday in the `:weeks` (default 4) weeks before `date`.
  Comparing Tuesdays with Tuesdays removes the weekly rhythm that dominates app sales and downloads.

  `series` is a `%{Date => value}` map or a list of `{Date, value}`. Dates without a value (`nil`), dates in
  `:exclude` (e.g. incomplete days, the day of a release, days already flagged) and dates before `:not_before` are
  skipped. With fewer than `:min_samples` (default 3) usable days the result is
  `{:error, :insufficient_data}`.

      iex> series = %{~D[2026-10-06] => 10, ~D[2026-10-13] => 12, ~D[2026-10-20] => 14, ~D[2026-10-27] => nil}
      iex> {:ok, base} = ReviewRelay.Sales.Stats.weekday_baseline(series, ~D[2026-11-03])
      iex> {base.n, base.median, base.dates}
      {3, 12.0, [~D[2026-10-06], ~D[2026-10-13], ~D[2026-10-20]]}
      iex> ReviewRelay.Sales.Stats.weekday_baseline(series, ~D[2026-11-03], min_samples: 4)
      {:error, :insufficient_data}
  """
  @spec weekday_baseline(%{Date.t() => number_like()} | [{Date.t(), number_like()}], Date.t(), keyword()) ::
          {:ok, baseline()} | {:error, :insufficient_data}
  def weekday_baseline(series, %Date{} = date, opts \\ []) do
    weeks = Keyword.get(opts, :weeks, 4)
    min = Keyword.get(opts, :min_samples, @default_min_samples)
    exclude = MapSet.new(Keyword.get(opts, :exclude, []))
    not_before = Keyword.get(opts, :not_before)
    lookup = Map.new(series)

    pairs =
      for back <- weeks..1//-1,
          day = Date.add(date, -7 * back),
          not MapSet.member?(exclude, day),
          is_nil(not_before) or Date.compare(day, not_before) != :lt,
          value = to_float(Map.get(lookup, day)),
          not is_nil(value),
          do: {day, value}

    if length(pairs) < min do
      {:error, :insufficient_data}
    else
      samples = Enum.map(pairs, &elem(&1, 1))

      {:ok,
       %{
         samples: samples,
         dates: Enum.map(pairs, &elem(&1, 0)),
         n: length(samples),
         weeks: weeks,
         mean: mean(samples),
         median: median(samples),
         mad: mad(samples),
         stddev: stddev(samples)
       }}
    end
  end

  @doc """
  True when `n` is an integer of at least `min` (the minimum-sample guard used by all insight rules).

      iex> ReviewRelay.Sales.Stats.sufficient_sample?(5, 3)
      true
      iex> ReviewRelay.Sales.Stats.sufficient_sample?(nil, 3)
      false
  """
  @spec sufficient_sample?(term(), non_neg_integer()) :: boolean()
  def sufficient_sample?(n, min) when is_integer(n), do: n >= min
  def sufficient_sample?(_, _), do: false

  # ------------------------------------------------------------------------------------------------ confidence

  @doc """
  Classifies how far a detected change can be trusted. Input map (all keys optional, missing = unknown = worse):

  * `:samples` – number of comparable baseline days (or reviews, for rating metrics)
  * `:baseline` – level of the baseline (e.g. median daily downloads); tiny levels make percentages meaningless
  * `:z` – robust z-score of the observation (`robust_z/3`), sign is ignored
  * `:complete?` – `false` when the observed period contains incomplete or missing days
  * `:overlap?` – `true` when another event (a second release, a holiday) overlaps the comparison window

  Rules (`:high` needs everything, any missing prerequisite caps the result):

  * `:low` – fewer than 4 samples, a baseline below 20, an unknown `:z`, or `|z| < 2`
  * `:medium` – at least 4 samples, a baseline of at least 20, and `|z| >= 2`
  * `:high` – at least 8 samples, a baseline of at least 100, and `|z| >= 3.5`
  * `complete?: false` or `overlap?: true` lower the result by one level (`:high` to `:medium`, `:medium` to `:low`)

  The thresholds can be overridden with `:min_baseline` (20) – the other numbers are fixed so that all insights
  share one scale.

      iex> ReviewRelay.Sales.Stats.classify_confidence(%{samples: 8, baseline: 150, z: -4.0, complete?: true})
      :high
      iex> ReviewRelay.Sales.Stats.classify_confidence(%{samples: 8, baseline: 150, z: -4.0, complete?: false})
      :medium
      iex> ReviewRelay.Sales.Stats.classify_confidence(%{samples: 2, baseline: 500, z: 6.0})
      :low
      iex> ReviewRelay.Sales.Stats.classify_confidence(%{})
      :low
  """
  @spec classify_confidence(map()) :: confidence()
  def classify_confidence(input) when is_map(input) do
    samples = Map.get(input, :samples)
    baseline = to_float(Map.get(input, :baseline))
    z = input |> Map.get(:z) |> to_float() |> then(&(&1 && abs(&1)))
    min_baseline = Map.get(input, :min_baseline, 20)

    base_level =
      cond do
        is_nil(z) or is_nil(baseline) or not is_integer(samples) -> :low
        samples >= 8 and baseline >= 100 and z >= 3.5 -> :high
        samples >= 4 and baseline >= min_baseline and z >= 2.0 -> :medium
        true -> :low
      end

    if Map.get(input, :complete?) == false or Map.get(input, :overlap?) == true,
      do: lower(base_level),
      else: base_level
  end

  @doc """
  One level lower (`:high` to `:medium` to `:low`).

      iex> ReviewRelay.Sales.Stats.lower(:high)
      :medium
      iex> ReviewRelay.Sales.Stats.lower(:low)
      :low
  """
  @spec lower(confidence()) :: confidence()
  def lower(:high), do: :medium
  def lower(_), do: :low

  @doc """
  Numeric rank (`:low` 1, `:medium` 2, `:high` 3) for comparisons such as "at least medium".

      iex> ReviewRelay.Sales.Stats.confidence_rank(:medium) >= ReviewRelay.Sales.Stats.confidence_rank(:low)
      true
  """
  @spec confidence_rank(confidence() | String.t() | nil) :: 1..3
  def confidence_rank(:high), do: 3
  def confidence_rank("high"), do: 3
  def confidence_rank(:medium), do: 2
  def confidence_rank("medium"), do: 2
  def confidence_rank(_), do: 1
end
