defmodule ReviewRelay.Sales.Money do
  @moduledoc """
  Pure helpers for money that is **grouped per currency and never converted** (hard product rule 3: no invented FX
  rates). Owner: intelligence agent; used by `Metrics`, `Combined`, `Reports`, `Export` and the UI.

  A money value (`t:t/0`) is a map `%{"EUR" => Decimal.t(), "USD" => Decimal.t()}`. Rules:

  * Keys are upper-case ISO 4217 codes (`normalize_currency/1`). Amounts without a usable currency (free app rows
    carry no currency of proceeds) are **skipped**, never booked to a made-up currency.
  * `nil` as a *whole* value (not a map) means "no data" and shows as "—". An empty map means "rows exist, but none
    with money". Do not mix the two: use `nil` when a source has not delivered the period at all.
  * Amounts are `Decimal`s. Floats from outside are converted via `Decimal.from_float/1`; strings are parsed.
  * Formatting stays in `ReviewRelayWeb.Format.money/3` (call it once per currency, never sum currencies).
  * There is deliberately no function that adds amounts of different currencies. Conversion exists only in the
    earnings views on request (`ReviewRelay.Sales.FX`, `ReviewRelay.Sales.Earnings.convert/3`).
  """

  @type currency :: String.t()
  @type t :: %{currency() => Decimal.t()}
  @type amount :: Decimal.t() | number() | String.t() | nil

  @typedoc "Change of one currency between two periods; `abs`/`pct` are `nil` when not computable (missing side, zero base)."
  @type change :: %{abs: Decimal.t() | nil, pct: float() | nil}

  @doc "Empty money value (no entries)."
  @spec empty() :: t()
  def empty, do: %{}

  @doc """
  Upper-cased 3-letter currency code, or `nil` for blank/invalid input.

      iex> ReviewRelay.Sales.Money.normalize_currency(" eur ")
      "EUR"
      iex> ReviewRelay.Sales.Money.normalize_currency("")
      nil
      iex> ReviewRelay.Sales.Money.normalize_currency("EURO")
      nil
  """
  @spec normalize_currency(term()) :: currency() | nil
  def normalize_currency(code) when is_binary(code) do
    code = code |> String.trim() |> String.upcase()
    if Regex.match?(~r/\A[A-Z]{3}\z/, code), do: code, else: nil
  end

  def normalize_currency(_), do: nil

  @doc """
  Converts input to a `Decimal`, `nil` for blank/unparsable values.

      iex> ReviewRelay.Sales.Money.to_decimal("1.5")
      Decimal.new("1.5")
      iex> ReviewRelay.Sales.Money.to_decimal(2)
      Decimal.new(2)
      iex> ReviewRelay.Sales.Money.to_decimal("abc")
      nil
  """
  @spec to_decimal(amount()) :: Decimal.t() | nil
  def to_decimal(%Decimal{} = value), do: value
  def to_decimal(value) when is_integer(value), do: Decimal.new(value)
  def to_decimal(value) when is_float(value), do: Decimal.from_float(value)

  def to_decimal(value) when is_binary(value) do
    case Decimal.parse(String.trim(value)) do
      {decimal, ""} -> decimal
      _ -> nil
    end
  end

  def to_decimal(_), do: nil

  @doc """
  Adds `amount` to the entry of `currency`. Blank currency or unusable amount: unchanged.

      iex> ReviewRelay.Sales.Money.add(%{}, "EUR", "1.50") |> ReviewRelay.Sales.Money.add("EUR", 2)
      %{"EUR" => Decimal.new("3.50")}
      iex> ReviewRelay.Sales.Money.add(%{}, nil, 5)
      %{}
  """
  @spec add(t(), term(), amount()) :: t()
  def add(money, currency, amount) when is_map(money) do
    with code when is_binary(code) <- normalize_currency(currency),
         %Decimal{} = value <- to_decimal(amount) do
      Map.update(money, code, value, &Decimal.add(&1, value))
    else
      _ -> money
    end
  end

  @doc """
  Sums rows per currency. `currency_fun` and `amount_fun` extract the fields from a row.

      iex> rows = [%{c: "EUR", a: "1.00"}, %{c: "USD", a: "2.00"}, %{c: "EUR", a: "0.50"}, %{c: "", a: "9"}]
      iex> ReviewRelay.Sales.Money.sum_by_currency(rows, & &1.c, & &1.a)
      %{"EUR" => Decimal.new("1.50"), "USD" => Decimal.new("2.00")}
  """
  @spec sum_by_currency(Enumerable.t(), (term() -> term()), (term() -> amount())) :: t()
  def sum_by_currency(rows, currency_fun, amount_fun) do
    Enum.reduce(rows, %{}, fn row, acc -> add(acc, currency_fun.(row), amount_fun.(row)) end)
  end

  @doc """
  Merges money values by adding per currency; `nil` entries are ignored, all-`nil` gives `nil`.

      iex> ReviewRelay.Sales.Money.sum([%{"EUR" => Decimal.new(1)}, nil, %{"EUR" => Decimal.new(2), "USD" => Decimal.new(3)}])
      %{"EUR" => Decimal.new(3), "USD" => Decimal.new(3)}
      iex> ReviewRelay.Sales.Money.sum([nil, nil])
      nil
  """
  @spec sum([t() | nil]) :: t() | nil
  def sum(list) when is_list(list) do
    case Enum.reject(list, &is_nil/1) do
      [] -> nil
      values -> Enum.reduce(values, %{}, &Map.merge(&2, &1, fn _k, a, b -> Decimal.add(a, b) end))
    end
  end

  @doc """
  Negates every amount.

      iex> ReviewRelay.Sales.Money.negate(%{"EUR" => Decimal.new(2)})
      %{"EUR" => Decimal.new(-2)}
  """
  @spec negate(t() | nil) :: t() | nil
  def negate(nil), do: nil
  def negate(money), do: Map.new(money, fn {code, amount} -> {code, Decimal.negate(amount)} end)

  @doc """
  Per-currency change between two periods. Only currencies present on **both** sides are computed; a currency that is
  missing on one side yields `%{abs: nil, pct: nil}` (no data is not zero, and nothing is converted). `pct` is a ratio
  (`0.1` = +10 %) and `nil` for a zero base. Returns `nil` when either side is `nil` (period without data).

      iex> d = ReviewRelay.Sales.Money.delta(%{"EUR" => Decimal.new(110), "USD" => Decimal.new(5)}, %{"EUR" => Decimal.new(100)})
      iex> {d["EUR"].abs, d["EUR"].pct, d["USD"]}
      {Decimal.new(10), 0.1, %{abs: nil, pct: nil}}
  """
  @spec delta(t() | nil, t() | nil) :: %{currency() => change()} | nil
  def delta(nil, _), do: nil
  def delta(_, nil), do: nil

  def delta(current, previous) do
    (Map.keys(current) ++ Map.keys(previous))
    |> Enum.uniq()
    |> Map.new(fn code -> {code, change(Map.get(current, code), Map.get(previous, code))} end)
  end

  defp change(%Decimal{} = current, %Decimal{} = previous) do
    %{abs: Decimal.sub(current, previous), pct: ReviewRelay.Sales.Stats.pct_change(current, previous)}
  end

  defp change(_, _), do: %{abs: nil, pct: nil}

  @doc """
  Rounds all amounts to `digits` decimals (half-even, display only – never round before summing).

      iex> ReviewRelay.Sales.Money.round_to(%{"EUR" => Decimal.new("1.005")}, 2)
      %{"EUR" => Decimal.new("1.00")}
  """
  @spec round_to(t() | nil, non_neg_integer()) :: t() | nil
  def round_to(nil, _digits), do: nil

  def round_to(money, digits),
    do: Map.new(money, fn {code, amount} -> {code, Decimal.round(amount, digits, :half_even)} end)

  @doc "Currencies of a money value, sorted by descending absolute amount (ties by code)."
  @spec currencies(t() | nil) :: [currency()]
  def currencies(nil), do: []
  def currencies(money), do: money |> entries() |> Enum.map(&elem(&1, 0))

  @doc """
  `{currency, amount}` pairs sorted by descending absolute amount, ties by currency code (stable UI order).

      iex> ReviewRelay.Sales.Money.entries(%{"EUR" => Decimal.new(5), "USD" => Decimal.new(9)})
      [{"USD", Decimal.new(9)}, {"EUR", Decimal.new(5)}]
  """
  @spec entries(t() | nil) :: [{currency(), Decimal.t()}]
  def entries(nil), do: []

  def entries(money) do
    Enum.sort(money, fn {code_a, a}, {code_b, b} ->
      case Decimal.compare(Decimal.abs(a), Decimal.abs(b)) do
        :gt -> true
        :lt -> false
        :eq -> code_a <= code_b
      end
    end)
  end

  @doc "True for `nil` or a map without entries (nothing to show)."
  @spec empty?(t() | nil) :: boolean()
  def empty?(nil), do: true
  def empty?(money), do: map_size(money) == 0

  @doc ~S|JSON-safe form (`%{"EUR" => "12.50"}`), amounts as plain strings; `nil` stays `nil`.|
  @spec to_json(t() | nil) :: %{currency() => String.t()} | nil
  def to_json(nil), do: nil
  def to_json(money), do: Map.new(money, fn {code, amount} -> {code, Decimal.to_string(amount, :normal)} end)

  @doc "Inverse of `to_json/1`; entries with an invalid code or amount are dropped."
  @spec from_json(map() | nil) :: t() | nil
  def from_json(nil), do: nil

  def from_json(map) when is_map(map),
    do: Enum.reduce(map, %{}, fn {code, amount}, acc -> add(acc, code, amount) end)

  def from_json(_), do: nil
end
