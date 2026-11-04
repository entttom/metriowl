defmodule ReviewRelay.Sales.StatsTest do
  use ExUnit.Case, async: true

  alias ReviewRelay.Sales.Stats

  doctest ReviewRelay.Sales.Stats

  describe "aggregates" do
    test "mean, median, mad and stddev ignore nil and return nil for no values" do
      assert Stats.mean([2, nil, 4]) == 3.0
      assert Stats.median([5, nil, 1, 3]) == 3.0
      assert Stats.mad([nil]) == nil
      assert Stats.stddev([]) == nil
      assert Stats.mean([]) == nil
    end

    test "decimals are accepted" do
      assert Stats.mean([Decimal.new("1.5"), Decimal.new("2.5")]) == 2.0
      assert Stats.pct_change(Decimal.new("150"), Decimal.new("100")) == 0.5
    end

    test "sample standard deviation uses n - 1" do
      assert_in_delta Stats.stddev([1, 2, 3, 4]), 1.2909944, 1.0e-6
      assert Stats.stddev([4]) == nil
      assert Stats.stddev([4], population: true) == 0.0
    end

    test "mad of a constant series is zero" do
      assert Stats.mad([3, 3, 3, 3]) == 0.0
    end
  end

  describe "percentage change" do
    test "division by zero and missing sides give nil, not infinity" do
      assert Stats.pct_change(10, 0) == nil
      assert Stats.pct_change(0, 0) == nil
      assert Stats.pct_change(nil, 5) == nil
      assert Stats.pct_change(5, nil) == nil
      assert Stats.pct_change("x", 5) == nil
    end

    test "change from a positive base is a ratio" do
      assert Stats.pct_change(75, 100) == -0.25
      assert Stats.pct_change(0, 100) == -1.0
    end

    test "negative base is measured against its absolute value" do
      assert Stats.pct_change(-50, -100) == 0.5
    end

    test "abs_change keeps decimals and nil" do
      assert Stats.abs_change(Decimal.new("3.5"), Decimal.new("1.0")) == Decimal.new("2.5")
      assert Stats.abs_change(nil, 1) == nil
    end

    test "ratio guards the denominator" do
      assert Stats.ratio(3, 4) == 0.75
      assert Stats.ratio(3, 0) == nil
      assert Stats.ratio(nil, nil) == nil
    end
  end

  describe "robust z-score" do
    test "flags a strong drop against a stable baseline" do
      baseline = [100, 98, 103, 101, 99, 102, 100]
      z = Stats.robust_z(60, baseline)
      assert z < -3.5
    end

    test "is nil below the minimum sample" do
      assert Stats.robust_z(10, [1, 2, 3, 4]) == nil
      assert Stats.robust_z(10, [1, 2, 3, 4], min_samples: 4) != nil
      assert Stats.robust_z(nil, [1, 2, 3, 4, 5]) == nil
    end

    test "a flat baseline gives 0.0 for the same value and nil for a different one" do
      flat = [5, 5, 5, 5, 5]
      assert Stats.robust_z(5, flat) == 0.0
      assert Stats.robust_z(9, flat) == nil
    end

    test "mad of zero falls back to the mean absolute deviation" do
      baseline = [10, 10, 10, 10, 10, 10, 20]
      assert is_float(Stats.robust_z(30, baseline))
      assert Stats.robust_z(30, baseline) > 3.5
    end
  end

  describe "weekday baseline" do
    # Tuesdays in October 2026: 6, 13, 20, 27; the date under test is Tuesday 3 November.
    @series %{
      ~D[2026-10-06] => 10,
      ~D[2026-10-13] => 20,
      ~D[2026-10-20] => 30,
      ~D[2026-10-27] => 40,
      # other weekdays must not leak into the Tuesday baseline
      ~D[2026-10-28] => 1000
    }

    test "uses only the same weekday of the preceding weeks" do
      assert {:ok, base} = Stats.weekday_baseline(@series, ~D[2026-11-03])
      assert base.samples == [10.0, 20.0, 30.0, 40.0]
      assert base.median == 25.0
      assert base.mean == 25.0
      assert base.n == 4
    end

    test "accepts a list of tuples and respects :weeks" do
      assert {:ok, base} = Stats.weekday_baseline(Map.to_list(@series), ~D[2026-11-03], weeks: 2, min_samples: 2)
      assert base.samples == [30.0, 40.0]
    end

    test "skips excluded and missing days and enforces the minimum sample" do
      series = Map.put(@series, ~D[2026-10-20], nil)
      assert {:ok, base} = Stats.weekday_baseline(series, ~D[2026-11-03])
      assert base.n == 3

      assert {:error, :insufficient_data} =
               Stats.weekday_baseline(series, ~D[2026-11-03], exclude: [~D[2026-10-13]])

      assert {:error, :insufficient_data} = Stats.weekday_baseline(series, ~D[2026-11-03], min_samples: 4)
    end

    test "does not look at the date itself or the future" do
      series = Map.put(@series, ~D[2026-11-03], 999)
      assert {:ok, base} = Stats.weekday_baseline(series, ~D[2026-11-03])
      refute 999.0 in base.samples
    end

    test ":not_before drops older days (e.g. before the first import)" do
      assert {:error, :insufficient_data} =
               Stats.weekday_baseline(@series, ~D[2026-11-03], not_before: ~D[2026-10-20])
    end
  end

  describe "confidence" do
    test "small samples never reach high or medium" do
      assert Stats.classify_confidence(%{samples: 3, baseline: 1000, z: -9.0}) == :low
    end

    test "tiny baselines are low even with a huge relative change" do
      assert Stats.classify_confidence(%{samples: 12, baseline: 5, z: -9.0}) == :low
    end

    test "medium and high thresholds" do
      assert Stats.classify_confidence(%{samples: 4, baseline: 30, z: 2.1}) == :medium
      assert Stats.classify_confidence(%{samples: 8, baseline: 100, z: 3.5}) == :high
      assert Stats.classify_confidence(%{samples: 8, baseline: 100, z: 3.4}) == :medium
      assert Stats.classify_confidence(%{samples: 8, baseline: 100, z: 1.9}) == :low
    end

    test "incomplete days and overlapping events lower the level once" do
      full = %{samples: 8, baseline: 200, z: 5.0}
      assert Stats.classify_confidence(full) == :high
      assert Stats.classify_confidence(Map.put(full, :complete?, false)) == :medium
      assert Stats.classify_confidence(Map.put(full, :overlap?, true)) == :medium
      assert Stats.classify_confidence(%{full | samples: 4, baseline: 30, z: 2.5} |> Map.put(:complete?, false)) == :low
    end

    test "unknown inputs are low and the rank is ordered" do
      assert Stats.classify_confidence(%{samples: 9, baseline: 300}) == :low
      assert Stats.confidence_rank(:high) > Stats.confidence_rank(:medium)
      assert Stats.confidence_rank("medium") > Stats.confidence_rank("low")
      assert Stats.confidence_rank(nil) == 1
    end
  end

  test "sufficient_sample? is strict about types" do
    assert Stats.sufficient_sample?(7, 7)
    refute Stats.sufficient_sample?(6, 7)
    refute Stats.sufficient_sample?(nil, 1)
  end
end
