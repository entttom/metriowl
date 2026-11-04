defmodule ReviewRelay.Sales.Security.DatesTest do
  @moduledoc """
  QA: Pacific report days (DST switch days), comparison ranges (leap years, month ends), buckets (ISO weeks, months,
  years, partial buckets) and the clamps of the filter normalisation.
  """
  use ReviewRelay.DataCase, async: true

  alias ReviewRelay.Repo
  alias ReviewRelay.Sales.Filters

  describe "pacific_date/1" do
    test "agrees with the PostgreSQL time zone database for every hour of 2023 to 2030 (incl. 2026-03-08 and 2026-11-01)" do
      from = ~U[2023-01-01 00:00:00Z]
      to = ~U[2030-12-31 23:00:00Z]

      %{rows: rows} =
        Repo.query!(
          """
          SELECT h, ((h AT TIME ZONE 'UTC') AT TIME ZONE 'America/Los_Angeles')::date
          FROM generate_series($1::timestamp, $2::timestamp, interval '1 hour') AS h
          """,
          [DateTime.to_naive(from), DateTime.to_naive(to)]
        )

      assert length(rows) > 60_000

      wrong =
        for [naive, expected] <- rows,
            actual = naive |> DateTime.from_naive!("Etc/UTC") |> Filters.pacific_date(),
            actual != expected,
            do: {naive, expected, actual}

      assert wrong == []
    end

    test "the switch days at the minute boundary" do
      assert Filters.pacific_date(~U[2026-03-08 09:59:59Z]) == ~D[2026-03-08]
      assert Filters.pacific_date(~U[2026-03-09 06:59:59Z]) == ~D[2026-03-08]
      assert Filters.pacific_date(~U[2026-03-09 07:00:00Z]) == ~D[2026-03-09]
      assert Filters.pacific_date(~U[2026-11-01 06:59:59Z]) == ~D[2026-10-31]
      assert Filters.pacific_date(~U[2026-11-01 07:00:00Z]) == ~D[2026-11-01]
      assert Filters.pacific_date(~U[2026-11-02 07:59:59Z]) == ~D[2026-11-01]
      assert Filters.pacific_date(~U[2026-11-02 08:00:00Z]) == ~D[2026-11-02]
    end
  end

  describe "comparison ranges" do
    defp range(from, to, compare), do: Filters.compare_range(%{from: from, to: to, compare: compare})

    test "previous year of a leap day and of month ends" do
      assert range(~D[2024-02-29], ~D[2024-02-29], :previous_year) == {~D[2023-02-28], ~D[2023-02-28]}
      assert range(~D[2024-02-01], ~D[2024-02-29], :previous_year) == {~D[2023-02-01], ~D[2023-02-28]}
      assert range(~D[2025-02-28], ~D[2025-03-31], :previous_year) == {~D[2024-02-28], ~D[2024-03-31]}
      assert range(~D[2026-01-31], ~D[2026-01-31], :previous_year) == {~D[2025-01-31], ~D[2025-01-31]}
    end

    test "previous period has the same length, directly before, also across leap days and years" do
      for {from, to} <- [
            {~D[2024-03-01], ~D[2024-03-31]},
            {~D[2024-02-15], ~D[2024-03-15]},
            {~D[2026-01-01], ~D[2026-01-01]},
            {~D[2025-01-01], ~D[2025-12-31]}
          ] do
        {pf, pt} = range(from, to, :previous_period)
        assert Date.diff(pt, pf) == Date.diff(to, from)
        assert Date.add(pt, 1) == from
      end
    end

    test "none has no comparison range" do
      assert range(~D[2026-01-01], ~D[2026-01-31], :none) == nil
    end
  end

  describe "buckets" do
    test "weeks are ISO weeks (Monday), clipped and flagged partial" do
      [first | _] = buckets = Filters.buckets(~D[2026-01-01], ~D[2026-01-18], :week)
      assert first == %{date: ~D[2026-01-01], period_end: ~D[2026-01-04], days: 4, partial: true}
      assert Enum.map(buckets, & &1.date) == [~D[2026-01-01], ~D[2026-01-05], ~D[2026-01-12]]
      assert List.last(buckets).partial == false
      assert Enum.sum(Enum.map(buckets, & &1.days)) == 18
    end

    test "the year boundary week, leap February, and single-day ranges" do
      assert Filters.buckets(~D[2024-02-01], ~D[2024-03-31], :month)
             |> Enum.map(&{&1.date, &1.days, &1.partial}) == [{~D[2024-02-01], 29, false}, {~D[2024-03-01], 31, false}]

      assert [%{days: 1, partial: false}] = Filters.buckets(~D[2026-05-05], ~D[2026-05-05], :day)
      assert [%{days: 1, partial: true}] = Filters.buckets(~D[2026-05-05], ~D[2026-05-05], :month)
      assert Filters.buckets(~D[2026-05-06], ~D[2026-05-05], :day) == []

      years = Filters.buckets(~D[2023-06-01], ~D[2025-02-01], :year)
      assert Enum.map(years, &{&1.date.year, &1.partial}) == [{2023, true}, {2024, false}, {2025, true}]
    end

    test "buckets always tile the range without gaps or overlaps" do
      :rand.seed(:exsss, {5, 6, 7})

      for _ <- 1..200, granularity <- [:day, :week, :month, :year] do
        from = Date.add(~D[2023-01-01], :rand.uniform(1500))
        to = Date.add(from, :rand.uniform(400))
        buckets = Filters.buckets(from, to, granularity)
        assert hd(buckets).date == from and List.last(buckets).period_end == to

        buckets
        |> Enum.chunk_every(2, 1, :discard)
        |> Enum.each(fn [a, b] -> assert Date.add(a.period_end, 1) == b.date end)
      end
    end
  end

  describe "normalize_filters/2" do
    @today ~D[2026-11-04]

    test "never goes beyond yesterday, before Apple's start, or beyond five years" do
      f = Filters.normalize_filters(%{"from" => "1900-01-01", "to" => "2999-12-31"}, today: @today)
      assert f.to == ~D[2026-11-03]
      assert Date.diff(f.to, f.from) + 1 <= Filters.max_range_days()
      assert Date.compare(f.from, ~D[2008-07-10]) != :lt
    end

    test "garbage in every field falls back to defaults" do
      f =
        Filters.normalize_filters(
          %{
            "from" => "NaN",
            "to" => "",
            "granularity" => "../../",
            "compare" => "x",
            "country" => "'; DROP",
            "platform" => "<b>",
            "currency" => "EURO",
            "apps" => ",,, ,"
          },
          today: @today
        )

      assert %{granularity: :day, compare: :previous_period, country: nil, platform: nil, currency: nil, app_ids: nil} =
               f
    end

    test "apps are intersected with the allowed list and an empty intersection stays empty" do
      f = Filters.normalize_filters(%{"apps" => "a,b,x"}, today: @today, allowed_app_ids: ["a", "c"])
      assert f.app_ids == ["a"]

      f = Filters.normalize_filters(%{"apps" => "x,y"}, today: @today, allowed_app_ids: ["a"])
      assert f.app_ids == []
    end

    test "apps from non-binary input are ignored" do
      f = Filters.normalize_filters(%{"apps" => [1, %{}, nil, "a"]}, today: @today)
      assert f.app_ids == ["a"]
    end
  end
end
