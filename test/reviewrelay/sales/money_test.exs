defmodule ReviewRelay.Sales.MoneyTest do
  use ExUnit.Case, async: true

  alias ReviewRelay.Sales.Money

  doctest ReviewRelay.Sales.Money

  defp d(value), do: Decimal.new(value)

  test "currencies are never mixed: sums are grouped per currency" do
    rows = [
      %{cur: "EUR", amount: "1.10"},
      %{cur: "USD", amount: Decimal.new("2.00")},
      %{cur: "eur", amount: 3},
      %{cur: "JPY", amount: 150.0}
    ]

    assert Money.sum_by_currency(rows, & &1.cur, & &1.amount) == %{
             "EUR" => d("4.10"),
             "USD" => d("2.00"),
             "JPY" => d("150.0")
           }
  end

  test "rows without a usable currency or amount are skipped, not booked elsewhere" do
    rows = [%{cur: nil, amount: "5"}, %{cur: "", amount: "5"}, %{cur: "EUR", amount: nil}, %{cur: "EUR", amount: "x"}]
    assert Money.sum_by_currency(rows, & &1.cur, & &1.amount) == %{}
  end

  test "sum merges money values and keeps nil as no data" do
    assert Money.sum([%{"EUR" => d(1)}, nil, %{"EUR" => d(2), "USD" => d(5)}]) == %{"EUR" => d(3), "USD" => d(5)}
    assert Money.sum([]) == nil
    assert Money.sum([nil]) == nil
    assert Money.sum([%{}, nil]) == %{}
  end

  test "delta only compares currencies present on both sides" do
    delta = Money.delta(%{"EUR" => d(80), "USD" => d(10)}, %{"EUR" => d(100), "GBP" => d(3)})

    assert delta["EUR"] == %{abs: d(-20), pct: -0.2}
    assert delta["USD"] == %{abs: nil, pct: nil}
    assert delta["GBP"] == %{abs: nil, pct: nil}
    assert Money.delta(nil, %{"EUR" => d(1)}) == nil
    assert Money.delta(%{"EUR" => d(1)}, nil) == nil
  end

  test "delta from a zero base has no percentage" do
    assert Money.delta(%{"EUR" => d(5)}, %{"EUR" => d(0)}) == %{"EUR" => %{abs: d(5), pct: nil}}
  end

  test "entries are ordered by absolute amount, ties by currency code" do
    money = %{"EUR" => d(5), "USD" => d(-9), "AUD" => d(5)}
    assert Money.entries(money) == [{"USD", d(-9)}, {"AUD", d(5)}, {"EUR", d(5)}]
    assert Money.currencies(money) == ["USD", "AUD", "EUR"]
    assert Money.currencies(nil) == []
  end

  test "negate, round_to, empty?" do
    assert Money.negate(%{"EUR" => d("1.5")}) == %{"EUR" => d("-1.5")}
    assert Money.negate(nil) == nil
    assert Money.round_to(%{"EUR" => d("2.345")}, 2) == %{"EUR" => d("2.34")}
    assert Money.empty?(nil)
    assert Money.empty?(%{})
    refute Money.empty?(%{"EUR" => d(0)})
  end

  test "json round trip keeps amounts exact" do
    money = %{"EUR" => d("12.50"), "USD" => d("0.07")}
    json = Money.to_json(money)
    assert json == %{"EUR" => "12.50", "USD" => "0.07"}
    assert Money.from_json(json) == money
    assert Money.from_json(%{"EURO" => "1", "EUR" => "x"}) == %{}
    assert Money.to_json(nil) == nil
    assert Money.from_json(nil) == nil
  end

  test "to_decimal parses strings with surrounding spaces and rejects garbage" do
    assert Money.to_decimal(" 1.25 ") == d("1.25")
    assert Money.to_decimal("1.25abc") == nil
    assert Money.to_decimal("") == nil
    assert Money.to_decimal(:x) == nil
  end
end
