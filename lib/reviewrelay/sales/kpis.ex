defmodule ReviewRelay.Sales.Kpis do
  @moduledoc """
  Shape of the figures shown for one period (`kpis`) and the change between two periods (`delta`). Pure; this module
  is the contract between the metrics agent (fills it) and the UI agent (renders it). Owner: intelligence agent.

  ## Vocabulary (hard product rule 2) – keys of `t:t/0`

  Count keys are `integer | nil`; **`nil` = no data for this measure** (render "—"), never `0`.

  | key | meaning | source |
  |---|---|---|
  | `downloads` | `first_downloads + redownloads` (units of app rows); `nil` if both are `nil` | Sales reports (`SalesDaily`) |
  | `first_downloads` | first-time downloads (`kind "download"`, free and paid) | Sales reports |
  | `redownloads` | re-downloads (`kind "redownload"`) | Sales reports |
  | `updates` | updates (`kind "update"`), not part of `downloads` | Sales reports |
  | `impressions` | app viewed for more than a second (Apple definition, counts, not unique devices) | Analytics reports (`SalesEngagement`) |
  | `page_views` | product page views | Analytics reports |
  | `units_sold` | net units of paid-app downloads, IAP and subscriptions (`ProductKinds.unit_sold?/2`); a count, not financial | Sales reports |
  | `refund_units` | absolute value of negative units | Sales reports |
  | `transactions` | number of report rows (purchases), *not* units | Sales reports |

  Money keys exist **only for financial actors** (`Actor.financial?/1`); for everybody else the keys are *absent* (not
  `nil`, not `0`). Value: `nil` (no data) or `ReviewRelay.Sales.Money.t()` (per currency, never converted):

  | key | meaning |
  |---|---|
  | `proceeds` | `developer_proceeds x units` after Apple's commission/tax (net of refunds) |
  | `revenue` | customer billing `customer_price x units`, includes taxes – label it as such |
  | `refund_proceeds` | absolute value of negative proceeds |

  Payouts are a separate concept (Finance reports, fiscal month, `Metrics.payouts/2`); actual bank payments are not
  available through the API.

  ## Delta

  `delta/2` returns, for every key of `current`, a `t:change/0` (`%{abs, pct}`; `pct` is a **ratio**, `0.1` = +10 %,
  `nil` for a zero base or a missing side). For money keys the value is a map `%{currency => change}` (see
  `Money.delta/2`). `nil` as a whole when there is no previous period (`compare: :none` or no data).
  """

  alias ReviewRelay.Sales.{Money, Stats}

  @count_keys ~w(downloads first_downloads redownloads updates impressions page_views units_sold refund_units transactions)a
  @money_keys ~w(proceeds revenue refund_proceeds)a

  @type count_key ::
          :downloads
          | :first_downloads
          | :redownloads
          | :updates
          | :impressions
          | :page_views
          | :units_sold
          | :refund_units
          | :transactions
  @type money_key :: :proceeds | :revenue | :refund_proceeds

  @type t :: %{
          required(count_key()) => non_neg_integer() | nil,
          optional(money_key()) => Money.t() | nil
        }

  @type change :: %{abs: number() | Decimal.t() | nil, pct: float() | nil}
  @type delta :: %{optional(count_key()) => change(), optional(money_key()) => %{String.t() => change()} | nil}

  @doc "Count keys in display order."
  @spec count_keys() :: [count_key()]
  def count_keys, do: @count_keys

  @doc "Money keys (financial actors only) in display order."
  @spec money_keys() :: [money_key()]
  def money_keys, do: @money_keys

  @doc """
  KPI map with every measure unknown (`nil`). With `financial?: true` the money keys are present (also `nil`), otherwise
  they are omitted.

      iex> ReviewRelay.Sales.Kpis.empty(false) |> Map.has_key?(:proceeds)
      false
      iex> ReviewRelay.Sales.Kpis.empty(true).proceeds
      nil
      iex> ReviewRelay.Sales.Kpis.empty(false).downloads
      nil
  """
  @spec empty(boolean()) :: t()
  def empty(financial?) do
    keys = if financial?, do: @count_keys ++ @money_keys, else: @count_keys
    Map.new(keys, &{&1, nil})
  end

  @doc """
  Removes the money keys (for non-financial actors).

      iex> ReviewRelay.Sales.Kpis.strip_money(%{downloads: 1, proceeds: %{}})
      %{downloads: 1}
  """
  @spec strip_money(map()) :: map()
  def strip_money(kpis) when is_map(kpis), do: Map.drop(kpis, @money_keys)

  @doc """
  Change between two KPI maps (see moduledoc). `nil` when `previous` is `nil`.

      iex> d = ReviewRelay.Sales.Kpis.delta(%{downloads: 120, updates: nil}, %{downloads: 100, updates: 5})
      iex> d.downloads
      %{abs: 20, pct: 0.2}
      iex> d.updates
      %{abs: nil, pct: nil}
      iex> ReviewRelay.Sales.Kpis.delta(%{downloads: 1}, nil)
      nil
  """
  @spec delta(map(), map() | nil) :: delta() | nil
  def delta(current, previous) when is_map(current) and is_map(previous) do
    Map.new(current, fn {key, value} -> {key, delta_value(key, value, Map.get(previous, key))} end)
  end

  def delta(_current, _previous), do: nil

  defp delta_value(key, value, previous) when key in @money_keys, do: Money.delta(value, previous)

  defp delta_value(_key, value, previous),
    do: %{abs: Stats.abs_change(value, previous), pct: Stats.pct_change(value, previous)}
end
