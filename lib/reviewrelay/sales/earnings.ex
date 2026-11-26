defmodule ReviewRelay.Sales.Earnings do
  @moduledoc """
  Earnings ("Einnahmen") of both stores, refunds kept apart, and the optional conversion into one currency
  (`docs/SALES_DASHBOARDS_CONCEPT.md`, sections 2, 3 and 5). Read model for `ReviewRelay.Sales.Charts` and
  `ReviewRelay.Sales.Home`; financial actors only (every SQL function returns `[]` otherwise).

  ## Definitions

  * **App Store:** developer proceeds of the sales reports (after Apple's commission, without taxes) of the positive
    rows. Refunds are the proceeds of the refunded rows, as a positive amount, and are **not** subtracted.
  * **Google Play, settled months** (a month with lines of the earnings report): the earnings report lines of the
    transaction day – every non-refund line (charge, Google fee, tax) is earnings, the refund lines are refunds.
    Amounts are in the merchant currency.
  * **Google Play, other days:** the customer billing of the sales report (charged amounts incl. taxes, in the buyer's
    currency) multiplied by a **quote** = net earnings ÷ charged amount of the **last three settled months**, looked
    up per app and buyer country, else per app and buyer currency, else per buyer currency over all apps. The quote
    contains Google's conversion into the merchant currency, so an estimate is in the merchant currency. Without any
    settled month a fixed quote of `0.70` (15 % fee, taxes flat) applies and the amount stays in the buyer's
    currency. Refunds use the same quote. As soon as a month is settled its real figures replace the estimate.
  * **Payouts:** finance reports (Apple fiscal month) and Google earnings reports, per month.

  Nothing here is labelled as estimated in the UI (product decision); the definitions explain it once.

  ## Rows

  `t:row/0`: `date` (start of the time unit), `store`, `app_id`, `dim` (country, kind or product key, `""` without
  such a split), `title` (product title, may be `""`), `currency`, `earnings` and `refunds` (`Decimal`, `>= 0` for
  refunds; earnings can be negative only for Google fee corrections).
  """

  alias ReviewRelay.Sales.{ChartQuery, Filters}

  @fixed_quote Decimal.new("0.70")
  @quote_months 3

  @type row :: %{
          date: Date.t(),
          store: String.t(),
          app_id: String.t(),
          dim: String.t(),
          title: String.t(),
          currency: String.t(),
          earnings: Decimal.t(),
          refunds: Decimal.t()
        }

  @doc "The fixed quote used when no Google Play month is settled yet."
  def fixed_quote, do: @fixed_quote

  @doc """
  Earnings rows of `from..to` for the query params `q` (see `ReviewRelay.Sales.Query.params/2`), grouped by `unit`
  (`:day | :week | :month | :year`) and split by `dim` (`"none"`, `"app"`, `"store"`, `"country"`, `"kind"`,
  `"product"`). Must run inside `ReviewRelay.Sales.Query.run/2`.
  """
  @spec rows(map(), map(), Date.t(), Date.t(), atom(), String.t()) :: [row()]
  def rows(%{financial?: false}, _q, _from, _to, _unit, _dim), do: []

  def rows(ctx, q, from, to, unit, dim) do
    sql_dim = if dim in ~w(country kind product), do: dim, else: "none"
    unit_text = Atom.to_string(unit)

    apple =
      ctx
      |> ChartQuery.apple_earnings(q, from, to, unit_text, sql_dim)
      |> Enum.map(&Map.merge(&1, %{store: "apple", dim: dim_key(sql_dim, &1.dim, "apple")}))

    apple ++ google(ctx, q, from, to, unit, sql_dim)
  end

  @doc "Payout rows (one `date` per month) of the months touched by `from..to`; `dim` as in `rows/6` (`country` only)."
  @spec payouts(map(), map(), Date.t(), Date.t(), String.t()) :: [row()]
  def payouts(%{financial?: false}, _q, _from, _to, _dim), do: []

  def payouts(ctx, q, from, to, dim) do
    sql_dim = if dim == "country", do: "country", else: "none"
    ChartQuery.payouts(ctx, q, month(from), month(to), sql_dim)
  end

  # ------------------------------------------------------------------------------------------------ Google Play

  defp google(ctx, q, from, to, unit, sql_dim) do
    settled_months = ChartQuery.google_settled_months(ctx)
    settled = MapSet.new(settled_months)

    settled_rows =
      ctx
      |> ChartQuery.google_settled(q, from, to, sql_dim)
      |> Enum.map(&Map.put(&1, :dim, dim_key(sql_dim, &1.dim, "google_play")))
      |> Enum.filter(&kind_match?(&1, q))

    billing =
      ctx
      |> ChartQuery.google_billing(q, from, to, sql_dim)
      |> Enum.reject(&MapSet.member?(settled, month(&1.date)))

    estimated =
      case billing do
        [] ->
          []

        list ->
          quotes = quotes(ctx, Enum.take(settled_months, @quote_months))
          Enum.map(list, &estimate(&1, quotes, sql_dim))
      end

    (settled_rows ++ estimated)
    |> Enum.map(fn row -> %{row | date: Filters.bucket_start(row.date, unit)} |> Map.put(:store, "google_play") end)
    |> Enum.map(&Map.drop(&1, [:country, :kind]))
    |> merge_rows()
  end

  defp estimate(row, quotes, sql_dim) do
    {ratio, currency} = quote_for(quotes, row.app_id, row.country, row.currency)

    row
    |> Map.merge(%{
      currency: currency,
      earnings: mult(row.earnings, ratio),
      refunds: mult(row.refunds, ratio),
      dim: dim_key(sql_dim, row.dim, "google_play")
    })
  end

  defp mult(amount, ratio), do: amount |> Decimal.mult(ratio) |> Decimal.round(4)

  @doc false
  # The quotes of the estimate from the settled `months` (newest first, at most three).
  def quotes(_ctx, []), do: %{levels: [%{}, %{}, %{}]}

  def quotes(ctx, months) do
    net =
      ctx
      |> ChartQuery.google_quote_net(months)
      |> Enum.group_by(&{&1.app_id, &1.country})
      |> Map.new(fn {key, list} ->
        best = Enum.max_by(list, &Decimal.to_float(Decimal.abs(&1.earnings)))
        {key, {best.currency, best.earnings}}
      end)

    eligible =
      ctx
      |> ChartQuery.google_quote_billing(months)
      |> Enum.group_by(&{&1.app_id, &1.country})
      |> Enum.flat_map(fn {key, list} ->
        with [only] <- Enum.reject(list, &Decimal.eq?(&1.earnings, 0)),
             {merchant, amount} <- Map.get(net, key) do
          [
            %{
              app_id: elem(key, 0),
              country: elem(key, 1),
              buyer: only.currency,
              merchant: merchant,
              num: amount,
              den: only.earnings
            }
          ]
        else
          _ -> []
        end
      end)

    %{
      levels: [
        level(eligible, &{&1.app_id, &1.country, &1.buyer}),
        level(eligible, &{&1.app_id, &1.buyer}),
        level(eligible, & &1.buyer)
      ]
    }
  end

  defp level(eligible, key_fun) do
    eligible
    |> Enum.group_by(key_fun)
    |> Enum.flat_map(fn {key, list} ->
      merchant = list |> Enum.group_by(& &1.merchant) |> Enum.max_by(fn {_c, l} -> length(l) end) |> elem(0)
      same = Enum.filter(list, &(&1.merchant == merchant))
      den = Enum.reduce(same, Decimal.new(0), &Decimal.add(&2, &1.den))
      num = Enum.reduce(same, Decimal.new(0), &Decimal.add(&2, &1.num))

      if Decimal.gt?(den, 0), do: [{key, {Decimal.div(num, den), merchant}}], else: []
    end)
    |> Map.new()
  end

  @doc false
  def quote_for(%{levels: [l1, l2, l3]}, app_id, country, currency) do
    Map.get(l1, {app_id, country, currency}) || Map.get(l2, {app_id, currency}) || Map.get(l3, currency) ||
      {@fixed_quote, currency}
  end

  # ------------------------------------------------------------------------------------------------ helpers

  @doc """
  Product kind group ("Art") of a row kind or a raw Google product type: `"subscription"`, `"iap"`, `"app"` (paid
  apps and downloads) or `"other"`.

      iex> ReviewRelay.Sales.Earnings.kind_group("subscription")
      "subscription"
      iex> ReviewRelay.Sales.Earnings.kind_group("download")
      "app"
      iex> ReviewRelay.Sales.Earnings.kind_group("inapp")
      "iap"
  """
  @spec kind_group(String.t() | nil) :: String.t()
  def kind_group(kind) when kind in ["download", "redownload", "update", "paid_app", "app"], do: "app"
  def kind_group("iap"), do: "iap"
  def kind_group("subscription"), do: "subscription"

  def kind_group(kind) when is_binary(kind) do
    value = String.downcase(kind)

    cond do
      String.contains?(value, "sub") -> "subscription"
      Enum.any?(["inapp", "in app", "iap", "managed", "consumable"], &String.contains?(value, &1)) -> "iap"
      Enum.any?(["app", "application", "game"], &String.contains?(value, &1)) -> "app"
      true -> "other"
    end
  end

  def kind_group(_), do: "other"

  defp dim_key("kind", value, _store), do: kind_group(value)
  defp dim_key(_sql_dim, value, _store), do: value || ""

  # The earnings report has no product kind filter in SQL: its raw product type is grouped and filtered here.
  defp kind_match?(row, q) do
    case Map.get(q, :kind) do
      nil -> true
      kind -> kind_group(row.kind) == kind
    end
  end

  @doc "Adds up rows with the same date, store, app, dimension and currency."
  @spec merge_rows([row()]) :: [row()]
  def merge_rows(rows) do
    rows
    |> Enum.group_by(&{&1.date, &1.store, &1.app_id, &1.dim, &1.currency})
    |> Enum.map(fn {_key, [first | _] = list} ->
      %{
        first
        | earnings: Enum.reduce(list, Decimal.new(0), &Decimal.add(&2, &1.earnings)),
          refunds: Enum.reduce(list, Decimal.new(0), &Decimal.add(&2, &1.refunds)),
          title: Enum.find_value(list, "", &if(&1.title not in [nil, ""], do: &1.title))
      }
    end)
  end

  @doc """
  Converts rows into `target` with the rates of `table` (`ReviewRelay.Sales.FX`) on each row's date. Returns
  `{converted, leftover}`; `leftover` keeps the rows of currencies without a rate in their own currency.
  """
  @spec convert([row()], String.t(), term()) :: {[row()], [row()]}
  def convert(rows, target, table) do
    Enum.reduce(rows, {[], []}, fn row, {done, left} ->
      if row.currency == target do
        {[row | done], left}
      else
        with {:ok, earnings} <- ReviewRelay.Sales.FX.convert(table, row.earnings, row.currency, target, row.date),
             {:ok, refunds} <- ReviewRelay.Sales.FX.convert(table, row.refunds, row.currency, target, row.date) do
          {[%{row | currency: target, earnings: earnings, refunds: refunds} | done], left}
        else
          _ -> {done, [row | left]}
        end
      end
    end)
    |> then(fn {done, left} -> {Enum.reverse(done), Enum.reverse(left)} end)
  end

  defp month(%Date{} = date), do: date |> Date.to_iso8601() |> binary_part(0, 7)
end
