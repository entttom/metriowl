defmodule MetriOwl.Sales.Filters do
  @moduledoc """
  The filter map of all sales metrics and its normalisation (pure, no database). Owner: intelligence agent; the UI
  agent calls `normalize_filters/2` for every URL/param set, the metrics agent can rely on the invariants below.

  ## The filters map (`t:t/0`)

  | key | type | default / normalisation |
  |---|---|---|
  | `app_ids` | `nil \\| [String.t()]` | `nil` = all apps the actor may access. A list is intersected with `:allowed_app_ids` (may become `[]` = nothing accessible, results must be empty) |
  | `from` | `Date` | inclusive; default `to - 29` (30 days) |
  | `to` | `Date` | inclusive; default **yesterday PT**; never later than yesterday PT (Apple has no report for today) |
  | `granularity` | `:day \\| :week \\| :month \\| :year` | explicit value kept; default by range length: up to 92 days `:day`, up to 400 days `:week`, longer `:month` |
  | `compare` | `:previous_period \\| :previous_year \\| :none` | default `:previous_period` |
  | `country` | `nil \\| "DE"` | two letters, upper-cased; anything else `nil` |
  | `platform` | `nil \\| "ios" \\| "macos" \\| "tvos" \\| "visionos" \\| "android" \\| "other"` | lower-cased; anything else `nil`. `"android"` is Google Play |
  | `store` | `nil \\| "apple" \\| "google_play"` | `nil` = both stores. Other values become `nil`. Platform `"android"` belongs to `"google_play"`, every other platform to `"apple"`: a contradicting pair (`store: "apple"`, `platform: "android"`) is allowed and simply yields no rows |
  | `currency` | `nil \\| "EUR"` | three letters, upper-cased; anything else `nil`. Filters money to one currency; never converts |
  | `period` | `nil \\| 1 \\| 7 \\| 30 \\| 90 \\| 365` | a relative preset ("the last n days up to yesterday PT"): wins over `from`/`to`, which are then computed from it, so a stored filter set rolls on every day. `1` is the **last report day**: the day of the option `:last_day` (the last day every store has delivered, `MetriOwl.Sales.Home.last_day/2`), yesterday PT without it. Anything else `nil` |
  | `kind` | `nil \\| "app" \\| "iap" \\| "subscription"` | product kind: `"app"` = downloads, re-downloads, updates and paid apps, `"iap"` = in-app purchases, `"subscription"` = auto-renewable subscriptions. Restricts the sales rows; app-level statistics (impressions, page views, Google installs) are kept for `"app"` only, subscription reports for `"subscription"` only |
  | `amounts` | `nil \\| "converted" \\| "payouts"` | how money is shown: `nil` = per currency (never converted, the default), `"converted"` = converted into the target currency (`MetriOwl.Sales.Preferences`), `"payouts"` = actual payouts per month. Read by the earnings views only (`MetriOwl.Sales.Charts`, `MetriOwl.Sales.Home`); every other figure stays per currency |
  | `activity` | `nil \\| "active" \\| "revenue"` | only apps with activity in the period: `"active"` = any download, install, unit sold or money, `"revenue"` = money (financial actors only, the UI drops it otherwise). Applies to the app list, never to totals |

  Invariants after `normalize_filters/2`: `from <= to`, `to <= yesterday PT`, `to >= 2008-07-10`, the range spans
  at most 1826 days (5 years); wrong or missing input is replaced by the default (or clamped), it never raises.
  Dates are Apple report days (Pacific time), see `pacific_date/1`.

  ## Buckets

  `buckets/3` defines the time buckets of a range for a granularity; every series of every module (overview, combined,
  funnel, previous period) must use it so that the UI can align current and previous series by index. Weeks start on
  Monday (ISO). The first/last bucket is clipped to the range and flagged `partial: true`.
  """

  @type granularity :: :day | :week | :month | :year
  @type compare :: :previous_period | :previous_year | :none
  @type t :: %{
          app_ids: [String.t()] | nil,
          from: Date.t(),
          to: Date.t(),
          granularity: granularity(),
          compare: compare(),
          country: String.t() | nil,
          platform: String.t() | nil,
          store: String.t() | nil,
          currency: String.t() | nil,
          period: pos_integer() | nil,
          kind: String.t() | nil,
          activity: String.t() | nil,
          amounts: String.t() | nil
        }

  @typedoc """
  A time bucket: covers `date..period_end` (inclusive, both inside the filter range), `days` = number of days covered,
  `partial` = shorter than the calendar week/month/year because the range starts or ends inside it.
  """
  @type bucket :: %{date: Date.t(), period_end: Date.t(), days: pos_integer(), partial: boolean()}

  @min_date ~D[2008-07-10]
  @default_days 30
  @max_range_days 1826
  @granularities [:day, :week, :month, :year]
  @compares [:previous_period, :previous_year, :none]
  @platforms ~w(ios macos tvos visionos android other)
  @stores ~w(apple google_play)
  @periods [1, 7, 30, 90, 365]
  # Days of history that charts show for the single day of `period: 1`.
  @trend_days 14
  @kinds ~w(app iap subscription)
  @activities ~w(active revenue)
  @amounts ~w(converted payouts)

  # The `sales_daily.kind` / `sales_facts.product_kind` values of a product kind filter.
  @kind_values %{
    "app" => ~w(download redownload update),
    "iap" => ~w(iap),
    "subscription" => ~w(subscription)
  }

  @doc "Longest allowed range in days."
  @spec max_range_days() :: pos_integer()
  def max_range_days, do: @max_range_days

  @doc "Granularities in display order."
  @spec granularities() :: [granularity()]
  def granularities, do: @granularities

  @doc "Relative period presets in days, in display order."
  @spec periods() :: [pos_integer()]
  def periods, do: @periods

  @doc "Product kind filter values in display order."
  @spec kinds() :: [String.t()]
  def kinds, do: @kinds

  @doc "Activity filter values in display order."
  @spec activities() :: [String.t()]
  def activities, do: @activities

  @doc "Money display modes besides the default (per currency, `nil`)."
  @spec amounts() :: [String.t()]
  def amounts, do: @amounts

  @doc """
  The row kinds (`sales_daily.kind`, `sales_facts.product_kind`) of a product kind filter, `nil` for no filter.

      iex> MetriOwl.Sales.Filters.kind_values("app")
      ["download", "redownload", "update"]
      iex> MetriOwl.Sales.Filters.kind_values(nil)
      nil
  """
  @spec kind_values(String.t() | nil) :: [String.t()] | nil
  def kind_values(kind), do: Map.get(@kind_values, kind)

  # ------------------------------------------------------------------------------------------------ time

  @doc """
  The Apple report day (Pacific time, US DST rules: second Sunday of March 02:00 to first Sunday of November 02:00)
  of a UTC `DateTime`. Used for "yesterday" everywhere; there is no time zone database in the dependencies.

      iex> MetriOwl.Sales.Filters.pacific_date(~U[2026-11-04 06:59:00Z])
      ~D[2026-11-03]
      iex> MetriOwl.Sales.Filters.pacific_date(~U[2026-07-01 06:59:00Z])
      ~D[2026-06-30]
      iex> MetriOwl.Sales.Filters.pacific_date(~U[2026-07-01 07:00:00Z])
      ~D[2026-07-01]
  """
  @spec pacific_date(DateTime.t()) :: Date.t()
  def pacific_date(%DateTime{} = utc) do
    offset_hours = if dst?(utc), do: -7, else: -8
    utc |> DateTime.add(offset_hours * 3600, :second) |> DateTime.to_date()
  end

  @doc "Today in Pacific time (`pacific_date(DateTime.utc_now())`)."
  @spec pacific_today() :: Date.t()
  def pacific_today, do: pacific_date(DateTime.utc_now())

  @doc "Latest day with a possible Apple report: yesterday in Pacific time."
  @spec latest_report_day(Date.t()) :: Date.t()
  def latest_report_day(%Date{} = today), do: Date.add(today, -1)

  defp dst?(utc) do
    year = utc.year
    start = DateTime.new!(nth_sunday(year, 3, 2), ~T[10:00:00], "Etc/UTC")
    stop = DateTime.new!(nth_sunday(year, 11, 1), ~T[09:00:00], "Etc/UTC")
    DateTime.compare(utc, start) != :lt and DateTime.compare(utc, stop) == :lt
  end

  defp nth_sunday(year, month, n) do
    first = Date.new!(year, month, 1)
    first_sunday = 1 + rem(7 - Date.day_of_week(first), 7)
    Date.new!(year, month, first_sunday + 7 * (n - 1))
  end

  # ------------------------------------------------------------------------------------------------ normalisation

  @doc """
  Builds a valid filters map from URL params or a partial map (string or atom keys, strings or typed values).

  Options: `:today` (a `Date`, default `pacific_today/0` – pass it in tests), `:allowed_app_ids` (`:all` or the list of
  app ids of `Sales.Access.scope(actor)`; default `:all`), `:last_day` (the day of `period: 1`: a `Date` or a function
  without arguments, only called for that period).

      iex> f = MetriOwl.Sales.Filters.normalize_filters(%{}, today: ~D[2026-11-04])
      iex> {f.from, f.to, f.granularity, f.compare, f.app_ids}
      {~D[2026-10-05], ~D[2026-11-03], :day, :previous_period, nil}
      iex> f = MetriOwl.Sales.Filters.normalize_filters(%{"from" => "2026-09-10", "to" => "2026-09-01", "country" => "de"}, today: ~D[2026-11-04])
      iex> {f.from, f.to, f.country}
      {~D[2026-09-01], ~D[2026-09-10], "DE"}
  """
  @spec normalize_filters(map() | keyword(), keyword()) :: t()
  def normalize_filters(params, opts \\ [])

  def normalize_filters(params, opts) when is_list(params), do: normalize_filters(Map.new(params), opts)

  def normalize_filters(params, opts) when is_map(params) do
    today = Keyword.get_lazy(opts, :today, &pacific_today/0)
    latest = latest_report_day(today)

    period = period(fetch(params, :period))

    {from, to} =
      case period do
        nil ->
          to = (date(params, :to) || latest) |> clamp_day(latest)
          from = (date(params, :from) || Date.add(to, -(@default_days - 1))) |> clamp_day(latest)
          from |> order(to) |> limit_range()

        1 ->
          day = opts |> Keyword.get(:last_day) |> last_day(latest) |> clamp_day(latest)
          {day, day}

        days ->
          preset_range(days, today)
      end

    %{
      app_ids: app_ids(params, Keyword.get(opts, :allowed_app_ids, :all)),
      from: from,
      to: to,
      granularity: granularity(fetch(params, :granularity), from, to),
      compare: compare(fetch(params, :compare)),
      country: country(fetch(params, :country)),
      platform: platform(fetch(params, :platform)),
      store: store(fetch(params, :store)),
      currency: MetriOwl.Sales.Money.normalize_currency(fetch(params, :currency)),
      period: period,
      kind: one_of(fetch(params, :kind), @kinds),
      activity: one_of(fetch(params, :activity), @activities),
      amounts: one_of(fetch(params, :amounts), @amounts)
    }
  end

  defp last_day(fun, latest) when is_function(fun, 0), do: last_day(fun.(), latest)
  defp last_day(%Date{} = day, _latest), do: day
  defp last_day(_, latest), do: latest

  @doc """
  The filters for charts: a single day (`period: 1`) is no curve, so charts show the #{@trend_days} days that end with
  it, day by day. Every other filter map is returned unchanged.

      iex> f = MetriOwl.Sales.Filters.normalize_filters(%{"period" => "1"}, today: ~D[2026-11-04], last_day: ~D[2026-11-02])
      iex> {f.from, f.to}
      {~D[2026-11-02], ~D[2026-11-02]}
      iex> t = MetriOwl.Sales.Filters.trend_filters(f)
      iex> {t.from, t.to, t.granularity}
      {~D[2026-10-20], ~D[2026-11-02], :day}
  """
  @spec trend_filters(t()) :: t()
  def trend_filters(%{period: 1, to: to} = filters),
    do: %{filters | period: nil, from: Date.add(to, -(@trend_days - 1)), granularity: :day}

  def trend_filters(filters), do: filters

  @doc """
  Range for a preset of `days` days ending yesterday (7, 30, 90, 365 or any positive number).

      iex> MetriOwl.Sales.Filters.preset_range(7, ~D[2026-11-04])
      {~D[2026-10-28], ~D[2026-11-03]}
  """
  @spec preset_range(pos_integer(), Date.t()) :: {Date.t(), Date.t()}
  def preset_range(days, %Date{} = today) when is_integer(days) and days > 0 do
    to = latest_report_day(today)
    {Date.add(to, -(min(days, @max_range_days) - 1)), to}
  end

  @doc """
  Default granularity for a range: `:day` up to 92 days, `:week` up to 400 days, otherwise `:month`.

      iex> MetriOwl.Sales.Filters.default_granularity(~D[2026-10-05], ~D[2026-11-03])
      :day
      iex> MetriOwl.Sales.Filters.default_granularity(~D[2025-11-04], ~D[2026-11-03])
      :week
  """
  @spec default_granularity(Date.t(), Date.t()) :: granularity()
  def default_granularity(from, to) do
    days = Date.diff(to, from) + 1

    cond do
      days <= 92 -> :day
      days <= 400 -> :week
      true -> :month
    end
  end

  @doc """
  Filters as URL params (string keys, only non-`nil` values; dates ISO 8601, `app_ids` comma separated). A relative
  `period` is written instead of `from`/`to`, so the params stay relative.
  `normalize_filters(to_params(f), today: today)` gives `f` back (except `app_ids: []`, which is not representable in a URL).
  """
  @spec to_params(t()) :: %{String.t() => String.t()}
  def to_params(filters) do
    period = Map.get(filters, :period)

    [
      {"period", period && Integer.to_string(period)},
      {"from", if(is_nil(period), do: Date.to_iso8601(filters.from))},
      {"to", if(is_nil(period), do: Date.to_iso8601(filters.to))},
      {"granularity", Atom.to_string(filters.granularity)},
      {"compare", Atom.to_string(filters.compare)},
      {"apps", filters.app_ids && Enum.join(filters.app_ids, ",")},
      {"country", filters.country},
      {"platform", filters.platform},
      {"store", Map.get(filters, :store)},
      {"currency", filters.currency},
      {"kind", Map.get(filters, :kind)},
      {"activity", Map.get(filters, :activity)},
      {"amounts", Map.get(filters, :amounts)}
    ]
    |> Enum.reject(fn {_key, value} -> is_nil(value) or value == "" end)
    |> Map.new()
  end

  # ------------------------------------------------------------------------------------------------ ranges, buckets

  @doc """
  The comparison range for `compare`, or `nil` for `:none`. `:previous_period` is the range of the same length
  directly before `from`; `:previous_year` shifts both ends back one year (29 February becomes 28 February).

      iex> f = %{from: ~D[2026-10-05], to: ~D[2026-11-03], compare: :previous_period}
      iex> MetriOwl.Sales.Filters.compare_range(f)
      {~D[2026-09-05], ~D[2026-10-04]}
      iex> MetriOwl.Sales.Filters.compare_range(%{f | compare: :previous_year})
      {~D[2025-10-05], ~D[2025-11-03]}
      iex> MetriOwl.Sales.Filters.compare_range(%{f | compare: :none})
      nil
  """
  @spec compare_range(%{from: Date.t(), to: Date.t(), compare: compare()}) :: {Date.t(), Date.t()} | nil
  def compare_range(%{compare: :none}), do: nil

  def compare_range(%{compare: :previous_year, from: from, to: to}),
    do: {Date.shift(from, year: -1), Date.shift(to, year: -1)}

  def compare_range(%{compare: :previous_period, from: from, to: to}) do
    days = Date.diff(to, from) + 1
    previous_to = Date.add(from, -1)
    {Date.add(previous_to, -(days - 1)), previous_to}
  end

  @doc """
  Calendar start of the bucket that contains `date` (the grouping key of raw rows).

      iex> MetriOwl.Sales.Filters.bucket_start(~D[2026-11-04], :week)
      ~D[2026-11-02]
      iex> MetriOwl.Sales.Filters.bucket_start(~D[2026-11-04], :month)
      ~D[2026-11-01]
  """
  @spec bucket_start(Date.t(), granularity()) :: Date.t()
  def bucket_start(date, :day), do: date
  def bucket_start(date, :week), do: Date.beginning_of_week(date)
  def bucket_start(date, :month), do: Date.beginning_of_month(date)
  def bucket_start(date, :year), do: Date.new!(date.year, 1, 1)

  defp bucket_end(date, :day), do: date
  defp bucket_end(date, :week), do: Date.end_of_week(date)
  defp bucket_end(date, :month), do: Date.end_of_month(date)
  defp bucket_end(date, :year), do: Date.new!(date.year, 12, 31)

  @doc """
  All buckets of `from..to` (inclusive) for a granularity, clipped to the range, ascending.

      iex> MetriOwl.Sales.Filters.buckets(~D[2026-11-04], ~D[2026-11-10], :week)
      [
        %{date: ~D[2026-11-04], period_end: ~D[2026-11-08], days: 5, partial: true},
        %{date: ~D[2026-11-09], period_end: ~D[2026-11-10], days: 2, partial: true}
      ]
  """
  @spec buckets(Date.t(), Date.t(), granularity()) :: [bucket()]
  def buckets(%Date{} = from, %Date{} = to, granularity) when granularity in @granularities do
    if Date.compare(from, to) == :gt, do: [], else: build_buckets(from, to, granularity, [])
  end

  defp build_buckets(cursor, to, granularity, acc) do
    calendar_start = bucket_start(cursor, granularity)
    calendar_end = bucket_end(cursor, granularity)
    stop = if Date.compare(calendar_end, to) == :gt, do: to, else: calendar_end

    bucket = %{
      date: cursor,
      period_end: stop,
      days: Date.diff(stop, cursor) + 1,
      partial: cursor != calendar_start or stop != calendar_end
    }

    next = Date.add(stop, 1)

    if Date.compare(next, to) == :gt,
      do: Enum.reverse([bucket | acc]),
      else: build_buckets(next, to, granularity, [bucket | acc])
  end

  # ------------------------------------------------------------------------------------------------ parsing

  defp fetch(params, key), do: Map.get(params, key, Map.get(params, Atom.to_string(key)))

  defp date(params, key) do
    case fetch(params, key) do
      %Date{} = date ->
        date

      value when is_binary(value) ->
        case Date.from_iso8601(String.trim(value)) do
          {:ok, date} -> date
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp clamp_day(day, latest) do
    day |> min_date(latest) |> max_date(@min_date)
  end

  defp min_date(a, b), do: if(Date.compare(a, b) == :gt, do: b, else: a)
  defp max_date(a, b), do: if(Date.compare(a, b) == :lt, do: b, else: a)

  defp order(from, to), do: if(Date.compare(from, to) == :gt, do: {to, from}, else: {from, to})

  defp limit_range({from, to}) do
    earliest = Date.add(to, -(@max_range_days - 1))
    {max_date(from, earliest), to}
  end

  defp granularity(value, from, to) do
    parsed =
      case value do
        atom when atom in @granularities -> atom
        text when is_binary(text) -> Enum.find(@granularities, &(Atom.to_string(&1) == String.downcase(text)))
        _ -> nil
      end

    parsed || default_granularity(from, to)
  end

  defp compare(value) do
    parsed =
      case value do
        atom when atom in @compares -> atom
        text when is_binary(text) -> Enum.find(@compares, &(Atom.to_string(&1) == String.downcase(text)))
        _ -> nil
      end

    parsed || :previous_period
  end

  defp country(value) when is_binary(value) do
    code = value |> String.trim() |> String.upcase()
    if Regex.match?(~r/\A[A-Z]{2}\z/, code), do: code, else: nil
  end

  defp country(_), do: nil

  defp platform(value) when is_binary(value) do
    value = value |> String.trim() |> String.downcase()
    if value in @platforms, do: value
  end

  defp platform(_), do: nil

  defp store(value) when is_binary(value) do
    value = value |> String.trim() |> String.downcase()
    if value in @stores, do: value
  end

  defp store(_), do: nil

  defp period(value) when is_integer(value) and value in @periods, do: value

  defp period(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {days, ""} when days in @periods -> days
      _ -> nil
    end
  end

  defp period(_), do: nil

  defp one_of(value, allowed) when is_binary(value) do
    value = value |> String.trim() |> String.downcase()
    if value in allowed, do: value
  end

  defp one_of(_value, _allowed), do: nil

  @doc "The stores a sales source can belong to."
  @spec stores() :: [String.t()]
  def stores, do: @stores

  @doc """
  The store a `platform` value belongs to: `"android"` is Google Play, everything else App Store.

      iex> MetriOwl.Sales.Filters.store_of_platform("android")
      "google_play"
      iex> MetriOwl.Sales.Filters.store_of_platform("ios")
      "apple"
  """
  @spec store_of_platform(String.t() | nil) :: String.t()
  def store_of_platform("android"), do: "google_play"
  def store_of_platform(_), do: "apple"

  defp app_ids(params, allowed) do
    requested =
      case fetch(params, :app_ids) || fetch(params, :apps) || fetch(params, :app_id) do
        list when is_list(list) -> list
        text when is_binary(text) -> String.split(text, ",")
        _ -> []
      end

    ids =
      requested
      |> Enum.filter(&is_binary/1)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq()

    cond do
      ids == [] -> nil
      allowed == :all -> ids
      is_list(allowed) -> Enum.filter(ids, &(&1 in allowed))
    end
  end
end
