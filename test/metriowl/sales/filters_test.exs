defmodule MetriOwl.Sales.FiltersTest do
  use ExUnit.Case, async: true

  alias MetriOwl.Sales.{Filters, Kpis, Metrics}

  doctest MetriOwl.Sales.Filters
  doctest MetriOwl.Sales.Kpis

  @today ~D[2026-11-04]
  @yesterday ~D[2026-11-03]

  defp norm(params, opts \\ []), do: Filters.normalize_filters(params, Keyword.put_new(opts, :today, @today))

  describe "defaults" do
    test "last 30 days ending yesterday, compare previous period, no restrictions" do
      assert norm(%{}) == %{
               app_ids: nil,
               from: ~D[2026-10-05],
               to: @yesterday,
               granularity: :day,
               compare: :previous_period,
               country: nil,
               platform: nil,
               store: nil,
               currency: nil,
               period: nil,
               kind: nil,
               activity: nil,
               amounts: nil
             }
    end

    test "Metrics.normalize_filters/2 delegates" do
      assert Metrics.normalize_filters(%{}, today: @today) == norm(%{})
    end

    test "keyword lists and atom keys work like string keys" do
      assert norm(from: ~D[2026-09-01], to: ~D[2026-09-30]) == norm(%{"from" => "2026-09-01", "to" => "2026-09-30"})
    end
  end

  describe "period 1, the last report day" do
    test "is the day of :last_day, a date or a function" do
      for last <- [~D[2026-11-01], fn -> ~D[2026-11-01] end] do
        f = norm(%{"period" => "1"}, last_day: last)
        assert {f.from, f.to, f.period, f.granularity} == {~D[2026-11-01], ~D[2026-11-01], 1, :day}
        assert Filters.compare_range(f) == {~D[2026-10-31], ~D[2026-10-31]}
        assert Filters.to_params(f)["period"] == "1"
      end
    end

    test "is yesterday without :last_day and never later" do
      assert norm(%{"period" => 1}).from == @yesterday
      assert norm(%{"period" => 1}, last_day: @today).to == @yesterday
    end

    test "other periods never ask for the last day" do
      assert norm(%{"period" => "7"}, last_day: fn -> flunk("asked") end).from == ~D[2026-10-28]
    end

    test "charts show the 14 days up to it, other filters stay" do
      trend = %{"period" => "1"} |> norm(last_day: ~D[2026-11-01]) |> Filters.trend_filters()
      assert {trend.from, trend.to} == {~D[2026-10-19], ~D[2026-11-01]}
      assert Filters.trend_filters(norm(%{"period" => "7"})) == norm(%{"period" => "7"})
    end
  end

  describe "dates" do
    test "to is never later than yesterday (Apple has no report for today)" do
      assert norm(%{"to" => "2026-12-31"}).to == @yesterday
      assert norm(%{"to" => "2026-11-04"}).to == @yesterday

      assert norm(%{"from" => "2027-01-01", "to" => "2027-02-01"}) |> then(&{&1.from, &1.to}) ==
               {@yesterday, @yesterday}
    end

    test "from after to is swapped" do
      f = norm(%{"from" => "2026-09-10", "to" => "2026-09-01"})
      assert {f.from, f.to} == {~D[2026-09-01], ~D[2026-09-10]}
    end

    test "invalid dates fall back to the defaults" do
      f = norm(%{"from" => "garbage", "to" => "2026-13-45"})
      assert {f.from, f.to} == {~D[2026-10-05], @yesterday}
      assert norm(%{"from" => 42, "to" => nil}).to == @yesterday
    end

    test "only from: the range ends yesterday; only to: 30 days before it" do
      assert norm(%{"from" => "2026-10-01"}) |> then(&{&1.from, &1.to}) == {~D[2026-10-01], @yesterday}
      assert norm(%{"to" => "2026-08-31"}) |> then(&{&1.from, &1.to}) == {~D[2026-08-02], ~D[2026-08-31]}
    end

    test "the range is limited to 5 years (1826 days) keeping the end" do
      f = norm(%{"from" => "2001-01-01", "to" => "2026-11-03"})
      assert f.to == @yesterday
      assert Date.diff(f.to, f.from) + 1 == Filters.max_range_days()
    end

    test "dates before the App Store existed are clamped" do
      f = norm(%{"from" => "1990-01-01", "to" => "1995-01-01"})
      assert f.from == ~D[2008-07-10]
      assert f.to == ~D[2008-07-10]
    end

    test "a single day is a valid range" do
      f = norm(%{"from" => "2026-10-10", "to" => "2026-10-10"})
      assert f.from == f.to
    end

    test "today defaults to the Pacific day" do
      f = Filters.normalize_filters(%{})
      assert f.to == Date.add(Filters.pacific_today(), -1)
    end
  end

  describe "granularity and compare" do
    test "an explicit granularity is kept, strings are accepted, invalid values use the range default" do
      assert norm(%{"granularity" => "month"}).granularity == :month
      assert norm(%{granularity: :year}).granularity == :year
      assert norm(%{"granularity" => "hour"}).granularity == :day
    end

    test "default granularity grows with the range" do
      assert norm(%{"from" => "2026-09-01"}).granularity == :day
      assert norm(%{"from" => "2025-12-01"}).granularity == :week
      assert norm(%{"from" => "2023-01-01"}).granularity == :month
    end

    test "compare parsing" do
      assert norm(%{"compare" => "previous_year"}).compare == :previous_year
      assert norm(%{"compare" => "none"}).compare == :none
      assert norm(%{compare: :none}).compare == :none
      assert norm(%{"compare" => "weird"}).compare == :previous_period
    end
  end

  describe "country, platform, currency" do
    test "are normalised or dropped" do
      f = norm(%{"country" => " de ", "platform" => "IOS", "currency" => "eur"})
      assert {f.country, f.platform, f.currency} == {"DE", "ios", "EUR"}

      f = norm(%{"country" => "DEU", "platform" => "windows", "currency" => "EURO"})
      assert {f.country, f.platform, f.currency} == {nil, nil, nil}

      f = norm(%{"country" => "", "platform" => "", "currency" => nil})
      assert {f.country, f.platform, f.currency} == {nil, nil, nil}
    end
  end

  describe "app ids" do
    test "lists and comma separated strings are cleaned" do
      assert norm(%{"app_ids" => " a, b ,,a"}).app_ids == ["a", "b"]
      assert norm(%{app_ids: ["x", "", nil, "x", "y"]}).app_ids == ["x", "y"]
      assert norm(%{"apps" => "a"}).app_ids == ["a"]
      assert norm(%{"app_id" => "solo"}).app_ids == ["solo"]
      assert norm(%{"app_ids" => ""}).app_ids == nil
      assert norm(%{"app_ids" => []}).app_ids == nil
    end

    test "are intersected with the accessible apps; nothing accessible gives an empty list" do
      assert norm(%{"app_ids" => "a,b,c"}, allowed_app_ids: ["b", "c", "z"]).app_ids == ["b", "c"]
      assert norm(%{"app_ids" => "a"}, allowed_app_ids: ["b"]).app_ids == []
      assert norm(%{}, allowed_app_ids: ["b"]).app_ids == nil
      assert norm(%{"app_ids" => "a"}, allowed_app_ids: :all).app_ids == ["a"]
    end
  end

  describe "url round trip" do
    test "to_params and normalize_filters are inverse" do
      f =
        norm(%{
          "from" => "2026-01-01",
          "to" => "2026-03-31",
          "granularity" => "week",
          "compare" => "previous_year",
          "app_ids" => "a,b",
          "country" => "DE",
          "platform" => "ios",
          "currency" => "EUR"
        })

      assert norm(Filters.to_params(f)) == f
      assert Filters.to_params(f)["apps"] == "a,b"
    end

    test "nil values are omitted" do
      params = Filters.to_params(norm(%{}))
      refute Map.has_key?(params, "country")
      refute Map.has_key?(params, "apps")
    end
  end

  describe "compare_range" do
    test "previous period has the same length and ends the day before" do
      f = norm(%{"from" => "2026-10-01", "to" => "2026-10-10"})
      assert Filters.compare_range(f) == {~D[2026-09-21], ~D[2026-09-30]}
    end

    test "previous year shifts both ends; leap day becomes 28 February" do
      f = %{from: ~D[2024-02-29], to: ~D[2024-03-10], compare: :previous_year}
      assert Filters.compare_range(f) == {~D[2023-02-28], ~D[2023-03-10]}
    end

    test "none has no range" do
      assert Filters.compare_range(norm(%{"compare" => "none"})) == nil
    end
  end

  describe "buckets" do
    test "days" do
      assert [%{date: ~D[2026-10-01], days: 1}, %{date: ~D[2026-10-02]}, %{date: ~D[2026-10-03]}] =
               Filters.buckets(~D[2026-10-01], ~D[2026-10-03], :day)
    end

    test "weeks start on Monday and the edges are clipped and flagged partial" do
      # 2026-10-01 is a Thursday
      assert Filters.buckets(~D[2026-10-01], ~D[2026-10-14], :week) == [
               %{date: ~D[2026-10-01], period_end: ~D[2026-10-04], days: 4, partial: true},
               %{date: ~D[2026-10-05], period_end: ~D[2026-10-11], days: 7, partial: false},
               %{date: ~D[2026-10-12], period_end: ~D[2026-10-14], days: 3, partial: true}
             ]
    end

    test "months and years" do
      assert [first, second] = Filters.buckets(~D[2026-01-15], ~D[2026-02-28], :month)
      assert {first.date, first.period_end, first.days, first.partial} == {~D[2026-01-15], ~D[2026-01-31], 17, true}

      assert {second.date, second.period_end, second.days, second.partial} ==
               {~D[2026-02-01], ~D[2026-02-28], 28, false}

      assert [y1, y2] = Filters.buckets(~D[2025-12-30], ~D[2026-01-02], :year)
      assert {y1.period_end, y1.days} == {~D[2025-12-31], 2}
      assert {y2.date, y2.days} == {~D[2026-01-01], 2}
    end

    test "buckets cover the range without gaps or overlaps for every granularity" do
      from = ~D[2025-11-17]
      to = ~D[2026-11-03]

      for granularity <- Filters.granularities() do
        buckets = Filters.buckets(from, to, granularity)
        assert hd(buckets).date == from
        assert List.last(buckets).period_end == to
        assert Enum.sum(Enum.map(buckets, & &1.days)) == Date.diff(to, from) + 1

        buckets
        |> Enum.chunk_every(2, 1, :discard)
        |> Enum.each(fn [a, b] -> assert Date.add(a.period_end, 1) == b.date end)
      end
    end

    test "bucket_start groups raw dates" do
      assert Filters.bucket_start(~D[2026-11-01], :week) == ~D[2026-10-26]
      assert Filters.bucket_start(~D[2026-11-04], :year) == ~D[2026-01-01]
    end

    test "an inverted range has no buckets" do
      assert Filters.buckets(~D[2026-10-03], ~D[2026-10-01], :day) == []
    end
  end

  describe "pacific day" do
    test "switches at 07:00 UTC in summer and 08:00 UTC in winter" do
      assert Filters.pacific_date(~U[2026-07-15 06:59:59Z]) == ~D[2026-07-14]
      assert Filters.pacific_date(~U[2026-07-15 07:00:00Z]) == ~D[2026-07-15]
      assert Filters.pacific_date(~U[2026-12-15 07:59:59Z]) == ~D[2026-12-14]
      assert Filters.pacific_date(~U[2026-12-15 08:00:00Z]) == ~D[2026-12-15]
    end

    test "DST boundaries 2026: starts 8 March 10:00 UTC, ends 1 November 09:00 UTC" do
      # 07:30 UTC is 23:30 the day before in winter time but 00:30 in summer time
      assert Filters.pacific_date(~U[2026-03-07 07:30:00Z]) == ~D[2026-03-06]
      assert Filters.pacific_date(~U[2026-03-09 07:30:00Z]) == ~D[2026-03-09]
      assert Filters.pacific_date(~U[2026-11-01 07:30:00Z]) == ~D[2026-11-01]
      assert Filters.pacific_date(~U[2026-11-02 07:30:00Z]) == ~D[2026-11-01]
    end

    test "presets end yesterday" do
      assert Filters.preset_range(30, @today) == {~D[2026-10-05], @yesterday}
      assert Filters.preset_range(365, @today) |> elem(1) == @yesterday
    end
  end

  describe "kpis" do
    test "empty kpis have no financial keys for non-financial actors" do
      refute Map.has_key?(Kpis.empty(false), :proceeds)
      assert Map.keys(Kpis.empty(true)) |> Enum.sort() == Enum.sort(Kpis.count_keys() ++ Kpis.money_keys())
      assert Enum.all?(Map.values(Kpis.empty(true)), &is_nil/1)
    end

    test "delta handles counts and money per currency" do
      current = %{downloads: 50, proceeds: %{"EUR" => Decimal.new(90)}}
      previous = %{downloads: 100, proceeds: %{"EUR" => Decimal.new(100), "USD" => Decimal.new(1)}}
      delta = Kpis.delta(current, previous)
      assert delta.downloads == %{abs: -50, pct: -0.5}
      assert delta.proceeds["EUR"] == %{abs: Decimal.new(-10), pct: -0.1}
      assert Kpis.delta(current, nil) == nil
    end

    test "delta never turns missing data into zero" do
      assert Kpis.delta(%{downloads: nil}, %{downloads: 10}).downloads == %{abs: nil, pct: nil}
      assert Kpis.delta(%{downloads: 10}, %{downloads: 0}).downloads == %{abs: 10, pct: nil}
      assert Kpis.delta(%{proceeds: nil}, %{proceeds: %{}}).proceeds == nil
    end
  end
end
