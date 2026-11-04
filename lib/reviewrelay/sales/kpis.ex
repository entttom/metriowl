defmodule ReviewRelay.Sales.Kpis do
  @moduledoc """
  Shape of the figures shown for one period (`kpis`) and the change between two periods (`delta`). Pure; this module
  is the contract between the metrics agent (fills it) and the UI agent (renders it). Owner: intelligence agent.

  ## Vocabulary (hard product rule 2) – keys of `t:t/0`

  Count keys are `integer | nil`; **`nil` = no data for this measure** (render "—"), never `0`.

  | key | meaning | source |
  |---|---|---|
  | `downloads` | `first_downloads + redownloads` (units of **Apple** app rows); `nil` if both are `nil`, also for Google Play only data (Google reports no downloads, see `installs`) | Sales reports (`SalesDaily`) |
  | `first_downloads` | first-time downloads (`kind "download"`, free and paid) of **Apple** app rows | Sales reports |
  | `redownloads` | re-downloads (`kind "redownload"`), Apple only (Google has no equivalent) | Sales reports |
  | `updates` | updates (`kind "update"`), Apple only, not part of `downloads` | Sales reports |
  | `impressions` | app viewed for more than a second (Apple definition, counts, not unique devices); Apple only, `nil` for Google | Analytics reports (`SalesEngagement`) |
  | `page_views` | product page views; Apple only, `nil` for Google | Analytics reports |
  | `installs` | **Google Play** daily user installs (`install_user`: users who installed the app on at least one device that day), from the `overview` rows only (never added to the `country` rows). **Not** Apple downloads | Install statistics |
  | `uninstalls` | Google Play daily user uninstalls (`uninstall_user`) | Install statistics |
  | `device_installs` | Google Play daily device installs (`install_device`, a user with two devices counts twice) | Install statistics |
  | `device_uninstalls` | Google Play daily device uninstalls (`uninstall_device`) | Install statistics |
  | `device_updates` | Google Play daily device updates (`update_device`), not comparable to Apple's `updates` | Install statistics |
  | `units_sold` | net units of paid-app purchases, IAP and subscriptions of **both stores** (`ProductKinds.unit_sold?/2`); a count, not financial. A Google paid app purchase (`download` row) is a purchase, never a download | Sales reports |
  | `refund_units` | absolute value of negative units (both stores; Google partial refunds count as one unit, UNVERIFIED) | Sales reports |
  | `transactions` | number of report rows (purchases) of both stores, *not* units | Sales reports |

  The Google active-device snapshot (`active_device`) is not additive and therefore not a KPI (see `Metrics.funnel/3`).
  `downloads` and `installs` are different measures of different stores and are never added up; every view that
  shows both says so.

  Money keys exist **only for financial actors** (`Actor.financial?/1`); for everybody else the keys are *absent* (not
  `nil`, not `0`). Value: `nil` (no data) or `ReviewRelay.Sales.Money.t()` (per currency, never converted):

  | key | meaning |
  |---|---|
  | `proceeds` | `developer_proceeds x units` after Apple's commission/tax (net of refunds). **Apple only**: Google Play reports no proceeds per sale, so they are unknown (absent from this map or `nil` for Google-only data), never `0` |
  | `revenue` | customer billing `customer_price x units`, includes taxes, **per currency of the customer, both stores** – label it as such. Amounts of different currencies are never added |
  | `refund_proceeds` | absolute value of negative proceeds (Apple only, like `proceeds`) |

  Payouts are a separate concept (Finance reports, fiscal month, `Metrics.payouts/2`); actual bank payments are not
  available through the API.

  ## Delta

  `delta/2` returns, for every key of `current`, a `t:change/0` (`%{abs, pct}`; `pct` is a **ratio**, `0.1` = +10 %,
  `nil` for a zero base or a missing side). For money keys the value is a map `%{currency => change}` (see
  `Money.delta/2`). `nil` as a whole when there is no previous period (`compare: :none` or no data).
  """

  alias ReviewRelay.Sales.{Money, Stats}

  @count_keys ~w(downloads first_downloads redownloads updates impressions page_views installs uninstalls device_installs
    device_uninstalls device_updates units_sold refund_units transactions)a
  @money_keys ~w(proceeds revenue refund_proceeds)a

  @type count_key ::
          :downloads
          | :first_downloads
          | :redownloads
          | :updates
          | :impressions
          | :page_views
          | :installs
          | :uninstalls
          | :device_installs
          | :device_uninstalls
          | :device_updates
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
