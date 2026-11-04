defmodule ReviewRelay.Sales.Rollup do
  @moduledoc """
  Pure folding of `sales_daily`/`sales_facts` rows into the figures of `ReviewRelay.Sales.Kpis` (no database, no
  clock). Owner: intelligence agent (3). Shared by `Metrics`, `Combined`, `ReleaseImpact`, `Insights`, `Reports`.

  A *row* is `%{kind, currency, units, gross, refund_units, tx, proceeds, refund_proceeds, customer_total}` (money as
  `Decimal` or `nil`); `currency` is `""` for rows without money.

  ## Definitions (hard product rule 2)

  * `first_downloads` / `redownloads` / `updates` – **gross** units of the kind (positive report units): a refund of a
    paid app does not un-download it; refunds are counted separately in `refund_units`.
  * `downloads` = `first_downloads + redownloads`.
  * `units_sold` – **net** units of `iap`, `subscription` and *paid* `download` rows (a download row with a proceeds
    currency; free app rows carry none).
  * `transactions` – report rows (purchases) of the same sold kinds, not units.
  * Money (`proceeds`, `revenue` = customer billing incl. taxes, `refund_proceeds`) is summed per currency over all
    kinds; rows without currency add nothing. Nothing is ever converted. `nil` amounts (Google Play reports no
    proceeds) add nothing: a currency whose proceeds are unknown does not appear in `proceeds`/`refund_proceeds`,
    it is never `0`. Revenue is grouped by the optional row key `customer_currency` (falls back to `currency`), so
    Google rows (`currency: ""`, `customer_currency: "EUR"`) show up as customer billing in EUR, and count as paid
    `download` rows (a Google sales row is always a charge).
  """

  alias ReviewRelay.Sales.{Kpis, Money, Stats}

  @type acc :: %{
          rows: non_neg_integer(),
          first: integer(),
          re: integer(),
          updates: integer(),
          sold: integer(),
          refund_units: integer(),
          tx: integer(),
          proceeds: Money.t(),
          revenue: Money.t(),
          refund_proceeds: Money.t()
        }

  @type eng :: %{optional(atom()) => non_neg_integer()}

  @doc "An accumulator without rows."
  @spec new() :: acc()
  def new do
    %{
      rows: 0,
      first: 0,
      re: 0,
      updates: 0,
      sold: 0,
      refund_units: 0,
      tx: 0,
      proceeds: %{},
      revenue: %{},
      refund_proceeds: %{}
    }
  end

  @doc "Adds one row."
  @spec add_row(acc(), map()) :: acc()
  def add_row(acc, row) do
    acc
    |> Map.update!(:rows, &(&1 + 1))
    |> count_kind(row)
    |> Map.update!(:refund_units, &(&1 + int(row.refund_units)))
    |> Map.update!(:proceeds, &Money.add(&1, row.currency, row[:proceeds]))
    |> Map.update!(:revenue, &Money.add(&1, billing_currency(row), row[:customer_total]))
    |> Map.update!(:refund_proceeds, &add_refund(&1, row.currency, row[:refund_proceeds]))
  end

  # Customer billing is in the customer's currency when the row says so (Google Play: no proceeds currency exists),
  # otherwise in the currency of proceeds (Apple).
  defp billing_currency(row) do
    case Map.get(row, :customer_currency) do
      code when is_binary(code) and code != "" -> code
      _ -> row.currency
    end
  end

  # A currency without any refund does not appear in `refund_proceeds`.
  defp add_refund(money, currency, %Decimal{} = amount),
    do: if(Decimal.gt?(amount, 0), do: Money.add(money, currency, amount), else: money)

  defp add_refund(money, _currency, _amount), do: money

  defp count_kind(acc, %{kind: "download"} = row) do
    acc = Map.update!(acc, :first, &(&1 + int(row.gross)))

    if row.currency != "" or billing_currency(row) != "",
      do: %{acc | sold: acc.sold + int(row.units), tx: acc.tx + int(row.tx)},
      else: acc
  end

  defp count_kind(acc, %{kind: "redownload"} = row), do: Map.update!(acc, :re, &(&1 + int(row.gross)))
  defp count_kind(acc, %{kind: "update"} = row), do: Map.update!(acc, :updates, &(&1 + int(row.gross)))

  defp count_kind(acc, %{kind: kind} = row) when kind in ["iap", "subscription"],
    do: %{acc | sold: acc.sold + int(row.units), tx: acc.tx + int(row.tx)}

  defp count_kind(acc, _row), do: acc

  @doc "Folds rows into one accumulator."
  @spec from_rows([map()]) :: acc()
  def from_rows(rows), do: Enum.reduce(rows, new(), &add_row(&2, &1))

  @doc "Adds two accumulators."
  @spec merge(acc(), acc()) :: acc()
  def merge(a, b) do
    %{
      rows: a.rows + b.rows,
      first: a.first + b.first,
      re: a.re + b.re,
      updates: a.updates + b.updates,
      sold: a.sold + b.sold,
      refund_units: a.refund_units + b.refund_units,
      tx: a.tx + b.tx,
      proceeds: merge_money(a.proceeds, b.proceeds),
      revenue: merge_money(a.revenue, b.revenue),
      refund_proceeds: merge_money(a.refund_proceeds, b.refund_proceeds)
    }
  end

  @doc "Merges a list of accumulators (`nil` entries are ignored); `nil` for an empty list."
  @spec merge_all([acc() | nil]) :: acc() | nil
  def merge_all(list) do
    case Enum.reject(list, &is_nil/1) do
      [] -> nil
      accs -> Enum.reduce(accs, &merge(&2, &1))
    end
  end

  defp merge_money(a, b), do: Map.merge(a, b, fn _code, x, y -> Decimal.add(x, y) end)

  defp int(nil), do: 0
  defp int(value) when is_integer(value), do: value
  defp int(value) when is_float(value), do: trunc(value)
  defp int(%Decimal{} = value), do: Decimal.to_integer(value)

  # ------------------------------------------------------------------------------------------------ engagement

  @doc "Adds `count` of `measure` (an atom such as `:impression`) to an engagement map."
  @spec add_eng(eng() | nil, atom(), integer()) :: eng()
  def add_eng(eng, measure, count), do: Map.update(eng || %{}, measure, count, &(&1 + count))

  @doc "Merges engagement maps; `nil` entries are ignored, `nil` for nothing."
  @spec merge_eng([eng() | nil]) :: eng() | nil
  def merge_eng(list) do
    case Enum.reject(list, &is_nil/1) do
      [] -> nil
      maps -> Enum.reduce(maps, %{}, fn m, acc -> Map.merge(acc, m, fn _k, a, b -> a + b end) end)
    end
  end

  # ------------------------------------------------------------------------------------------------ kpis

  @doc """
  KPI map for an accumulator (`nil` = no sales data: every count is `nil`) and engagement. Money keys only when
  `financial?`; `currency` (or `nil`) restricts the money to one currency.
  """
  @spec kpis(acc() | nil, eng() | nil, boolean(), String.t() | nil) :: Kpis.t()
  def kpis(acc, eng, financial?, currency \\ nil) do
    base =
      case acc do
        nil ->
          Kpis.empty(false)

        _ ->
          %{
            downloads: acc.first + acc.re,
            first_downloads: acc.first,
            redownloads: acc.re,
            updates: acc.updates,
            impressions: nil,
            page_views: nil,
            units_sold: acc.sold,
            refund_units: acc.refund_units,
            transactions: acc.tx
          }
      end

    base
    |> Map.put(:impressions, eng && Map.get(eng, :impression))
    |> Map.put(:page_views, eng && Map.get(eng, :page_view))
    |> add_money(acc, financial?, currency)
  end

  defp add_money(kpis, _acc, false, _currency), do: kpis

  defp add_money(kpis, nil, true, _currency), do: Map.merge(kpis, Map.new(Kpis.money_keys(), &{&1, nil}))

  defp add_money(kpis, acc, true, currency) do
    Map.merge(kpis, %{
      proceeds: only(acc.proceeds, currency),
      revenue: only(acc.revenue, currency),
      refund_proceeds: only(acc.refund_proceeds, currency)
    })
  end

  defp only(money, nil), do: money
  defp only(money, currency), do: Map.take(money, [currency])

  @doc "True when every count of the KPI map is `nil`."
  @spec empty_kpis?(map()) :: boolean()
  def empty_kpis?(kpis), do: Enum.all?(Kpis.count_keys(), &is_nil(Map.get(kpis, &1)))

  @doc "Currencies with money in an accumulator, largest absolute proceeds first."
  @spec currencies(acc() | nil) :: [String.t()]
  def currencies(nil), do: []

  def currencies(acc) do
    codes = Enum.uniq(Map.keys(acc.proceeds) ++ Map.keys(acc.revenue) ++ Map.keys(acc.refund_proceeds))
    ranked = Money.currencies(acc.proceeds)
    ranked ++ Enum.sort(codes -- ranked)
  end

  # ------------------------------------------------------------------------------------------------ dates

  @doc "Days `from..to` ascending; `[]` when `from` is after `to` (a `Date.range` would run backwards)."
  @spec days(Date.t(), Date.t()) :: [Date.t()]
  def days(from, to), do: if(Date.compare(from, to) == :gt, do: [], else: Enum.to_list(Date.range(from, to)))

  @doc "The earlier of two dates (`nil` is ignored)."
  @spec min_date(Date.t() | nil, Date.t() | nil) :: Date.t() | nil
  def min_date(nil, b), do: b
  def min_date(a, nil), do: a
  def min_date(a, b), do: if(Date.compare(a, b) == :gt, do: b, else: a)

  @doc "The later of two dates (`nil` is ignored)."
  @spec max_date(Date.t() | nil, Date.t() | nil) :: Date.t() | nil
  def max_date(nil, b), do: b
  def max_date(a, nil), do: a
  def max_date(a, b), do: if(Date.compare(a, b) == :lt, do: b, else: a)

  # ------------------------------------------------------------------------------------------------ ratios

  @doc "Conversion ratios of an engagement map (`nil` for a missing side or a zero denominator)."
  @spec rates(eng() | nil) :: %{view_rate: float() | nil, download_rate: float() | nil}
  def rates(nil), do: %{view_rate: nil, download_rate: nil}

  def rates(eng) do
    %{
      view_rate: Stats.ratio(Map.get(eng, :page_view), Map.get(eng, :impression)),
      download_rate: Stats.ratio(Map.get(eng, :first_time_download), Map.get(eng, :page_view))
    }
  end
end
