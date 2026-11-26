defmodule ReviewRelay.Sales.FX do
  @moduledoc """
  Optional conversion of sales money into one target currency with the ECB euro reference rates
  (`docs/SALES_DASHBOARDS_CONCEPT.md`, section 4). Money stays stored per currency (`ReviewRelay.Sales.Money`);
  this module only provides rates and conversion helpers for the display.

  Rates are server-wide (`ReviewRelay.Sales.ExchangeRate`, fetched by `ReviewRelay.Sales.FX.Fetch` through
  `ReviewRelay.Workers.ExchangeRates`). A rate is "units of the currency per 1 EUR"; EUR is always 1.

  Usage: load a `t:table/0` once for the period that is shown (`table/2`), then convert many amounts with the pure
  functions `rate/3`, `convert/5` and `convert_money/4` (no database access per amount).

  Rules:

  * The rate of the requested day applies; without one (weekend, holiday, not yet published) the latest earlier rate,
    looking back at most 10 days. A currency the ECB stopped publishing therefore has no rate later on.
  * A day after the newest stored rate uses the newest rate (the table may be a few hours behind); a day before the
    oldest rate has none.
  * Conversion: `amount / rate(from) * rate(to)`, full precision internally, rounded to 4 decimal places at the end.
  * A currency without any rate is never dropped: `convert/5` returns `:error`, `convert_money/4` returns it as
    leftover money next to the converted sum.
  * Demo mode (`ReviewRelay.DemoMode.enabled?/0`): `table/2` returns built-in fixed rates (constant across dates), so
    the demo shows converted values without network access. Outside demo mode an empty rate table converts nothing
    (everything is leftover); no rates are ever invented.
  """

  import Ecto.Query, only: [from: 2]
  require Ash.Query

  alias ReviewRelay.Sales.{ExchangeRate, Money}

  @max_gap_days 10
  @scale 4
  @active_days 30

  # Demo mode only: approximate units per 1 EUR, constant across dates.
  @fixed_rates %{
    "EUR" => "1",
    "USD" => "1.08",
    "GBP" => "0.85",
    "CHF" => "0.94",
    "JPY" => "162.5",
    "SEK" => "11.40",
    "NOK" => "11.70",
    "DKK" => "7.46",
    "PLN" => "4.30",
    "CZK" => "25.10",
    "HUF" => "395.0",
    "RON" => "4.97",
    "ISK" => "150.0",
    "AUD" => "1.65",
    "NZD" => "1.80",
    "CAD" => "1.50",
    "BRL" => "6.00",
    "MXN" => "20.0",
    "INR" => "92.0",
    "CNY" => "7.80",
    "HKD" => "8.45",
    "SGD" => "1.45",
    "KRW" => "1480",
    "IDR" => "17500",
    "MYR" => "4.90",
    "PHP" => "63.0",
    "THB" => "38.0",
    "ILS" => "4.00",
    "TRY" => "38.0",
    "ZAR" => "20.0"
  }

  # Currencies the ECB publishes reference rates for (used while no rates are stored yet).
  @known ~w(AUD BRL CAD CHF CNY CZK DKK EUR GBP HKD HUF IDR ILS INR ISK JPY KRW MXN MYR NOK NZD PHP PLN RON SEK SGD THB TRY USD ZAR)

  @typedoc """
  Rates loaded for a period (opaque; build it with `table/2`). `rates` maps a currency to `%{Date => rate}`,
  `newest` is the newest publication day stored, `fixed` holds the demo rates (constant across dates) or is `nil`.
  """
  @opaque table :: %{
            rates: %{String.t() => %{Date.t() => Decimal.t()}},
            newest: Date.t() | nil,
            fixed: %{String.t() => Decimal.t()} | nil
          }

  @doc """
  Loads the rates needed to convert amounts dated `from..to` (plus a lookback of #{@max_gap_days} days, so the last
  rate before `from` is found, and the newest rates when the period lies after them). Demo mode: fixed rates.
  """
  @spec table(Date.t(), Date.t()) :: table()
  def table(%Date{} = from, %Date{} = to) do
    if ReviewRelay.DemoMode.enabled?(),
      do: fixed_table(),
      else: load(Enum.min([from, to], Date), Enum.max([from, to], Date))
  end

  @doc """
  Table built from `[%{date: Date, currency: "USD", rate: Decimal}]` rows without database access (tests and callers
  that already hold rates). The newest row date counts as the newest publication day.
  """
  @spec from_rows([%{date: Date.t(), currency: String.t(), rate: Decimal.t() | number() | String.t()}]) :: table()
  def from_rows(rows) when is_list(rows) do
    rates =
      Enum.reduce(rows, %{}, fn row, acc ->
        with code when is_binary(code) <- Money.normalize_currency(row.currency),
             %Decimal{} = rate <- Money.to_decimal(row.rate),
             true <- Decimal.gt?(rate, 0) do
          Map.update(acc, code, %{row.date => rate}, &Map.put(&1, row.date, rate))
        else
          _ -> acc
        end
      end)

    newest = rows |> Enum.map(& &1.date) |> Enum.max(Date, fn -> nil end)
    %{rates: rates, newest: newest, fixed: nil}
  end

  @doc """
  Rate of `currency` per 1 EUR valid on `date`: the rate of that day or the latest earlier one (at most
  #{@max_gap_days} days back; after the newest stored day the newest rate). EUR is always 1. `nil` if none.
  """
  @spec rate(table(), String.t(), Date.t()) :: Decimal.t() | nil
  def rate(table, currency, %Date{} = date) do
    case Money.normalize_currency(currency) do
      nil -> nil
      "EUR" -> Decimal.new(1)
      code -> lookup(table, code, date)
    end
  end

  defp lookup(%{fixed: %{} = fixed}, code, _date), do: Map.get(fixed, code)
  defp lookup(%{newest: nil}, _code, _date), do: nil

  defp lookup(%{rates: rates, newest: newest}, code, date) do
    case Map.get(rates, code) do
      nil ->
        nil

      series ->
        date = if Date.after?(date, newest), do: newest, else: date
        Enum.find_value(0..@max_gap_days, fn back -> Map.get(series, Date.add(date, -back)) end)
    end
  end

  @doc """
  Converts `amount` in `from` currency, dated `date`, into `to` currency: `{:ok, Decimal}` rounded to 4 decimal
  places, or `:error` when a rate is missing. The same currency passes through unchanged.
  """
  @spec convert(table(), Decimal.t(), String.t(), String.t(), Date.t()) :: {:ok, Decimal.t()} | :error
  def convert(table, amount, from, to, %Date{} = date) do
    case convert_raw(table, amount, from, to, date) do
      {:ok, value, :same} -> {:ok, value}
      {:ok, value, :converted} -> {:ok, Decimal.round(value, @scale)}
      :error -> :error
    end
  end

  @doc """
  Converts a money value (`%{"USD" => Decimal, …}`) dated `date` into `to`: `{converted, leftover}`. `converted` is
  the sum of every convertible currency (rounded to 4 decimal places at the end), `leftover` the money of the
  currencies without a rate (never silently dropped). Entries already in `to` pass through unchanged.
  """
  @spec convert_money(table(), map(), String.t(), Date.t()) :: {Decimal.t(), map()}
  def convert_money(table, money, to, %Date{} = date) when is_map(money) do
    {sum, leftover} =
      Enum.reduce(money, {Decimal.new(0), %{}}, fn {currency, amount}, {sum, leftover} ->
        case convert_raw(table, amount, currency, to, date) do
          {:ok, value, _} -> {Decimal.add(sum, value), leftover}
          :error -> {sum, Map.put(leftover, currency, amount)}
        end
      end)

    {Decimal.round(sum, @scale), leftover}
  end

  defp convert_raw(table, amount, from, to, date) do
    with %Decimal{} = amount <- Money.to_decimal(amount),
         from when is_binary(from) <- Money.normalize_currency(from),
         to when is_binary(to) <- Money.normalize_currency(to) do
      if from == to, do: {:ok, amount, :same}, else: cross(table, amount, from, to, date)
    else
      _ -> :error
    end
  end

  defp cross(table, amount, from, to, date) do
    with %Decimal{} = rate_from <- rate(table, from, date),
         %Decimal{} = rate_to <- rate(table, to, date) do
      {:ok, amount |> Decimal.div(rate_from) |> Decimal.mult(rate_to), :converted}
    else
      _ -> :error
    end
  end

  @doc """
  Currencies for the target-currency picker, sorted, EUR included: the currencies with a rate in the last
  #{@active_days} days of stored data, the ECB's known list while none are stored, the fixed rates in demo mode.
  """
  @spec currencies() :: [String.t()]
  def currencies do
    cond do
      ReviewRelay.DemoMode.enabled?() ->
        @fixed_rates |> Map.keys() |> Enum.sort()

      newest = newest_date() ->
        since = Date.add(newest, -@active_days)

        from(r in "exchange_rates", where: r.date >= type(^since, :date), distinct: true, select: r.currency)
        |> ReviewRelay.Repo.all(prefix: "public")
        |> then(&["EUR" | &1])
        |> Enum.uniq()
        |> Enum.sort()

      true ->
        @known
    end
  end

  @doc "Newest stored publication day, `nil` when no rates are stored."
  @spec newest_date() :: Date.t() | nil
  def newest_date do
    from(r in "exchange_rates", select: max(r.date)) |> ReviewRelay.Repo.one(prefix: "public")
  end

  # ------------------------------------------------------------------------------------------------ loading

  defp fixed_table do
    %{rates: %{}, newest: nil, fixed: Map.new(@fixed_rates, fn {code, rate} -> {code, Decimal.new(rate)} end)}
  end

  defp load(from, to) do
    case newest_date() do
      nil ->
        %{rates: %{}, newest: nil, fixed: nil}

      newest ->
        lower = [from, newest] |> Enum.min(Date) |> Date.add(-@max_gap_days)

        rates =
          ExchangeRate
          |> Ash.Query.filter(date >= ^lower and date <= ^to)
          |> Ash.Query.select([:date, :currency, :rate])
          |> Ash.read!(actor: ReviewRelay.Actor.system("fx"))
          |> Enum.reduce(%{}, fn row, acc ->
            Map.update(acc, row.currency, %{row.date => row.rate}, &Map.put(&1, row.date, row.rate))
          end)

        %{rates: rates, newest: newest, fixed: nil}
    end
  end
end
