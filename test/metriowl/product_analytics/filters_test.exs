defmodule MetriOwl.ProductAnalytics.FiltersTest do
  use ExUnit.Case, async: true

  alias MetriOwl.ProductAnalytics.{Filters, SQLMacros}

  @today ~D[2026-11-26]
  @now ~N[2026-11-26 14:35:10]

  test "presets, calendar months and granularity" do
    assert %{from: ~D[2026-11-26], to: ~D[2026-11-26], granularity: :hour, range: "today"} =
             Filters.parse(%{"range" => "1d"}, @today, @now)

    assert %{from: ~D[2026-11-25], to: ~D[2026-11-25]} = Filters.parse(%{"range" => "yesterday"}, @today, @now)

    h24 = Filters.parse(%{"range" => "24h"}, @today, @now)
    assert h24.from_at == ~N[2026-11-25 15:00:00]
    assert h24.from == ~D[2026-11-25] and h24.granularity == :hour
    assert %{from_at: ~N[2026-11-24 15:00:00], to_at: ~N[2026-11-25 15:00:00]} = Filters.previous(h24)
    assert Filters.parse(%{"range" => "48h"}, @today, @now).granularity == :hour

    month = Filters.parse(%{"range" => "month"}, @today, @now)
    assert {month.from, month.to, month.granularity} == {~D[2026-11-01], @today, :day}
    assert %{from: ~D[2026-10-01], to: ~D[2026-10-26]} = Filters.previous(month)

    last = Filters.parse(%{"range" => "last_month"}, @today, @now)
    assert {last.from, last.to} == {~D[2026-10-01], ~D[2026-10-31]}
    assert %{from: ~D[2026-09-01], to: ~D[2026-09-30]} = Filters.previous(last)

    assert Filters.parse(%{"range" => "365d"}, @today, @now).granularity == :week
    assert Filters.parse(%{"range" => "30d", "g" => "month"}, @today, @now).granularity == :month
    # hours only for short ranges
    assert Filters.parse(%{"range" => "30d", "g" => "hour"}, @today, @now).granularity == :day

    all = Filters.parse(%{"range" => "all"}, @today, @now) |> Filters.resolve_all(~D[2024-01-15])
    assert all.from == ~D[2024-01-15] and all.granularity == :month
  end

  test "debug modes, dashboard-wide filters and the SQL parameter" do
    only = Filters.parse(%{"debug" => "only", "country" => "at", "event_name" => "purchase"}, @today, @now)
    assert only.debug and only.debug_only and only.country == "AT"
    assert Filters.to_query(only)["debug"] == "only"
    assert Filters.raw_only?(only)

    x = SQLMacros.extra(only)
    assert x["debug"] == "only" and x["event"] == "purchase" and x["extra"] == "1"

    plain = Filters.parse(%{}, @today, @now)
    refute Filters.raw_only?(plain)
    assert SQLMacros.extra(plain)["debug"] == "exclude"
    assert SQLMacros.extra(plain)["extra"] == nil
    assert Filters.parse(%{"country" => "Austria"}, @today, @now).country == nil
  end
end
