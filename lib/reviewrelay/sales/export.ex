defmodule ReviewRelay.Sales.Export do
  @moduledoc """
  CSV export of the sales views. **Owner: intelligence agent (3). Consumer: UI agent (`GET /api/sales/export`, the
  controller audits `sales.exported`).**

  ## Contract

  * `csv_stream/3` builds on `Sales.Metrics`/`Combined`/`Insights` (so access scope, financial protection, currency
    rules and "no data is not zero" apply unchanged) and returns `{:ok, stream, filename}`; `stream` yields iodata lines
    (each ends with `"\\r\\n"`), starting with the header. Views that are already bounded (countries, products, ...) are
    returned as a list; `:daily_detail` and `:insights` are produced lazily in chunks (31 days / 200 insights).
  * `kind` is one of `kinds/0` (atom or string). Unknown kind: `{:error, UserError}`. `:payouts` and every money column
    need a financial actor – otherwise `:payouts` is `{:error, UserError}` and the money columns are **not exported**
    (the header lacks them).
  * Money is exported **per currency, one row per bucket and currency** (long format, `currency` + amount columns),
    amounts as plain decimal strings (`"12.50"`, no thousands separators, no symbols). The count columns are filled in
    the **first** row of a bucket only (so summing a column never double counts). Counts that are `nil` ("no data")
    export as an **empty cell**, never `0`.
  * Dates are ISO 8601 Pacific report days. Ratios are plain decimals (`0.0345`), not percent strings. Column names are
    machine-readable and not localised.
  * Cells are encoded by `encode_row/1`: RFC 4180 quoting, and text starting with `=`, `+`, `-`, `@`, tab or CR is
    prefixed with `'` (CSV/formula injection through product titles).
  * Filename: `filename/2`, e.g. `sales-daily-2026-10-05_2026-11-03.csv`.

  ## Kinds

  `daily` (one row per bucket of the filter granularity), `daily_detail` (raw `sales_daily` rows: day, app, country,
  platform, store, kind), `countries`, `platforms`, `products`, `funnel` (Apple analytics), `installs` (Google Play
  install statistics: user/device installs, uninstalls, device updates per bucket), `combined`, `payouts` (financial
  only: Apple fiscal months and Google Play earnings lines per calendar month, one `store` column tells them apart) and
  `insights`.

  ## Stores

  Every row says which store it comes from: `store` is `apple` or `google_play` in `daily_detail`, `products`,
  `platforms` and `payouts`, `all` (both stores) or the store filter in `daily`, `stores` (`;`-separated) in
  `countries`. `downloads` is Apple's measure and stays empty for Google rows, `installs` is Google's; `units_sold`,
  `transactions` and the customer billing `revenue` are the same measures in both stores. Google `proceeds` columns are
  empty (not reported), never `0`. The Google earnings lines of `payouts` are exported per transaction type exactly as
  reported (no net amount is computed).

  ## BOM

  The stream does not start with a byte order mark (the controller adds `bom/0`, like the review export). Pass
  `bom: true` in `opts` to get it as part of the first line instead.
  """

  alias ReviewRelay.Actor
  alias ReviewRelay.Sales.{Access, Combined, Filters, Insights, Metrics, Money, Query, Rollup}
  alias ReviewRelay.UserError

  @kinds ~w(daily daily_detail countries platforms products funnel installs combined payouts insights)a
  @counts ~w(downloads first_downloads redownloads updates impressions page_views installs uninstalls device_installs
    device_uninstalls device_updates units_sold refund_units transactions)
  @count_keys ~w(downloads first_downloads redownloads updates impressions page_views installs uninstalls device_installs
    device_uninstalls device_updates units_sold refund_units transactions)a
  @money ~w(currency proceeds revenue refund_proceeds)
  @bom <<0xEF, 0xBB, 0xBF>>

  @type kind ::
          :daily
          | :daily_detail
          | :countries
          | :platforms
          | :products
          | :funnel
          | :installs
          | :combined
          | :payouts
          | :insights

  @doc "Export kinds."
  @spec kinds() :: [kind()]
  def kinds, do: @kinds

  @doc "The UTF-8 byte order mark."
  @spec bom() :: binary()
  def bom, do: @bom

  @doc "True for kinds that are financial as a whole (not exportable by non-financial actors)."
  @spec financial_kind?(kind()) :: boolean()
  def financial_kind?(:payouts), do: true
  def financial_kind?(_), do: false

  @doc """
  Column names of a kind. With `financial?: false` the money columns are left out.

      iex> ReviewRelay.Sales.Export.columns(:funnel, false)
      ["date", "period_end", "impressions", "page_views", "first_downloads", "redownloads", "view_rate", "download_rate"]
  """
  @spec columns(kind(), boolean()) :: [String.t()]
  def columns(:daily, financial?),
    do: ["date", "period_end", "store"] ++ @counts ++ if(financial?, do: @money, else: [])

  def columns(:daily_detail, financial?) do
    base = ~w(date app_id app country platform store kind units gross_units refund_units transactions)
    base ++ if(financial?, do: @money, else: [])
  end

  def columns(:countries, financial?),
    do: ["country", "stores"] ++ @counts ++ ["share_of_downloads"] ++ if(financial?, do: @money, else: [])

  def columns(:platforms, financial?),
    do: ["platform", "store"] ++ @counts ++ ["share_of_downloads"] ++ if(financial?, do: @money, else: [])

  def columns(:products, financial?),
    do:
      ["sku", "apple_identifier", "title", "kind", "store", "parent_sku", "app"] ++
        @counts ++ ["share_of_downloads"] ++ if(financial?, do: @money, else: [])

  def columns(:funnel, _financial?),
    do: ~w(date period_end impressions page_views first_downloads redownloads view_rate download_rate)

  def columns(:installs, _financial?),
    do: ~w(date period_end store installs uninstalls device_installs device_uninstalls device_updates)

  def columns(:combined, financial?) do
    base = ~w(date period_end downloads installs units_sold review_count avg_rating negative_reviews releases)
    base ++ if(financial?, do: ["currency", "proceeds", "revenue"], else: [])
  end

  def columns(:payouts, _financial?),
    do: ~w(store fiscal_month currency transaction_type lines earnings returns quantity regions)

  def columns(:insights, _financial?),
    do:
      ~w(period_start period_end app store kind metric severity confidence state change_pct observed baseline currency sample_size release_version)

  @doc """
  File name for an export.

      iex> f = %{from: ~D[2026-10-05], to: ~D[2026-11-03]}
      iex> ReviewRelay.Sales.Export.filename(:countries, f)
      "sales-countries-2026-10-05_2026-11-03.csv"
  """
  @spec filename(kind(), %{from: Date.t(), to: Date.t()}) :: String.t()
  def filename(kind, %{from: from, to: to}), do: "sales-#{kind}-#{Date.to_iso8601(from)}_#{Date.to_iso8601(to)}.csv"

  @doc """
  CSV for `kind` and `filters`. `opts`: `today:` (tests), `bom:` (default `false`, see the moduledoc).
  """
  @spec csv_stream(Actor.t(), kind() | String.t(), Filters.t(), keyword()) ::
          {:ok, Enumerable.t(), String.t()} | {:error, UserError.t()}
  def csv_stream(actor, kind, filters, opts \\ []) do
    with {:ok, kind} <- parse_kind(kind),
         :ok <- authorize(actor, kind),
         {:ok, rows} <- rows(actor, kind, filters, opts) do
      financial? = Access.financial?(actor)
      header = encode_row(columns(kind, financial?))
      header = if opts[:bom], do: [@bom, header], else: header
      {:ok, with_header(header, rows), filename(kind, filters)}
    end
  end

  defp with_header(header, rows) when is_list(rows), do: [header | rows]
  defp with_header(header, rows), do: Stream.concat([header], rows)

  # ------------------------------------------------------------------------------------------------ rows

  defp rows(actor, :daily, filters, opts) do
    financial? = Access.financial?(actor)
    %{series: series} = Metrics.overview(actor, %{filters | compare: :none}, opts)

    {:ok,
     Enum.flat_map(series, fn b ->
       money_rows(b, financial?, [b.date, b.period_end, filters.store || "all"], b)
     end)}
  end

  defp rows(actor, :countries, filters, opts) do
    lead = fn row -> [row.country, Enum.join(row.stores, ";")] end
    {:ok, breakdown_rows(actor, Metrics.by_country(actor, filters, opts), lead)}
  end

  defp rows(actor, :platforms, filters, opts) do
    lead = fn row -> [row.platform, Filters.store_of_platform(row.platform)] end
    {:ok, breakdown_rows(actor, Metrics.by_platform(actor, filters, opts), lead)}
  end

  defp rows(actor, :products, filters, opts) do
    lead = fn row ->
      [row.sku, row.apple_identifier, row.title, row.kind, row.store, row.parent_sku, row.app && row.app.name]
    end

    {:ok, breakdown_rows(actor, Metrics.by_product(actor, filters, opts), lead)}
  end

  defp rows(actor, :installs, filters, opts) do
    case Metrics.funnel(actor, filters, opts).google do
      nil ->
        {:ok, []}

      google ->
        {:ok,
         for b <- google.series do
           encode_row([
             b.date,
             b.period_end,
             "google_play",
             b.installs,
             b.uninstalls,
             b.device_installs,
             b.device_uninstalls,
             b.device_updates
           ])
         end}
    end
  end

  defp rows(actor, :funnel, filters, opts) do
    {:ok,
     for b <- Metrics.funnel(actor, filters, opts).series do
       encode_row([
         b.date,
         b.period_end,
         b.impressions,
         b.page_views,
         b.first_downloads,
         b.redownloads,
         ratio(b.view_rate),
         ratio(b.download_rate)
       ])
     end}
  end

  defp rows(actor, :combined, filters, opts) do
    financial? = Access.financial?(actor)
    result = Combined.series(actor, %{filters | compare: :none}, opts)

    {:ok,
     Enum.flat_map(result.buckets, fn b ->
       releases = Enum.map_join(b.releases, "; ", &"#{&1.app_name} #{&1.version}")

       lead = [
         b.date,
         b.period_end,
         b.downloads,
         b.installs,
         b.units_sold,
         b.review_count,
         rating(b.avg_rating),
         b.negative_reviews,
         releases
       ]

       if financial? do
         case currencies(b) do
           [] ->
             [encode_row(lead ++ [nil, nil, nil])]

           codes ->
             codes
             |> Enum.with_index()
             |> Enum.map(fn {cur, i} ->
               money = [cur, amount(get_money(b, :proceeds, cur)), amount(get_money(b, :revenue, cur))]
               encode_row(if(i == 0, do: lead, else: blank(lead)) ++ money)
             end)
         end
       else
         [encode_row(lead)]
       end
     end)}
  end

  defp rows(actor, :payouts, filters, opts) do
    case Metrics.payouts(actor, filters, opts) do
      {:ok, %{months: months, google: google}} ->
        {:ok, Enum.flat_map(months, &payout_rows/1) ++ Enum.flat_map(google.months, &google_payout_rows/1)}

      {:error, :forbidden} ->
        {:error, forbidden()}
    end
  end

  defp rows(actor, :daily_detail, filters, opts) do
    case Query.ctx(actor, opts) do
      nil -> {:ok, []}
      ctx -> detail_stream(ctx, filters)
    end
  end

  defp rows(actor, :insights, filters, _opts), do: {:ok, insight_stream(actor, filters)}

  # One row per currency (counts in the first row only) for views with KPI maps.
  defp breakdown_rows(actor, list, lead_fun) do
    financial? = Access.financial?(actor)
    Enum.flat_map(list, fn row -> money_rows(row, financial?, lead_fun.(row), row, true) end)
  end

  defp money_rows(row, financial?, lead, kpis, share? \\ false) do
    counts = Enum.map(@count_keys, &Map.get(kpis, &1))
    share = if share?, do: [ratio(Map.get(row, :share_of_downloads))], else: []

    if financial? do
      entries = currencies(row)

      case entries do
        [] ->
          [encode_row(lead ++ counts ++ share ++ [nil, nil, nil, nil])]

        _ ->
          entries
          |> Enum.with_index()
          |> Enum.map(fn {cur, index} ->
            money = [
              cur,
              amount(get_money(row, :proceeds, cur)),
              amount(get_money(row, :revenue, cur)),
              amount(get_money(row, :refund_proceeds, cur))
            ]

            cells = if index == 0, do: lead ++ counts ++ share, else: blank(lead ++ counts ++ share)
            encode_row(cells ++ money)
          end)
      end
    else
      [encode_row(lead ++ counts ++ share)]
    end
  end

  defp currencies(row) do
    [:proceeds, :revenue, :refund_proceeds]
    |> Enum.flat_map(&(row |> Map.get(&1) |> money_entries() |> Enum.map(fn {cur, _} -> cur end)))
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp money_entries(nil), do: []
  defp money_entries(money), do: Money.entries(money)

  defp get_money(row, key, currency), do: row |> Map.get(key) |> then(&(&1 && Map.get(&1, currency)))

  # The first row of a bucket carries the counts; further currency rows leave the cells before the money empty.
  defp blank(cells), do: Enum.map(cells, fn _ -> nil end)

  defp payout_rows(month) do
    lead_regions = Enum.join(month.regions, ";")

    case money_entries(month.earnings) do
      [] ->
        [encode_row(["apple", month.fiscal_month, nil, nil, nil, nil, nil, month.quantity, lead_regions])]

      entries ->
        entries
        |> Enum.with_index()
        |> Enum.map(fn {{cur, earnings}, index} ->
          returns = month.returns && Map.get(month.returns, cur)
          quantity = if index == 0, do: month.quantity

          encode_row([
            "apple",
            month.fiscal_month,
            cur,
            nil,
            nil,
            amount(earnings),
            amount(returns),
            quantity,
            lead_regions
          ])
        end)
    end
  end

  # Google Play earnings lines: one row per calendar month, merchant currency and transaction type, the amount with
  # the sign of the report. No net amount is exported (the sign convention of fee and tax lines is not verified).
  defp google_payout_rows(%{report_available: false}), do: []

  defp google_payout_rows(month) do
    for currency <- month.currencies, type <- currency.types do
      encode_row([
        "google_play",
        month.month,
        currency.currency,
        type.type,
        type.lines,
        amount(type.amount),
        nil,
        nil,
        "GP"
      ])
    end
  end

  # Raw daily rows in chunks of 31 days (the largest export; never held in memory as a whole).
  defp detail_stream(ctx, filters) do
    case Query.params(ctx, filters) do
      :none ->
        {:ok, []}

      q ->
        apps = Query.run(ctx, fn -> Query.apps(ctx, nil) end) |> Map.new(&{&1.id, &1.name})

        chunks =
          filters.from
          |> Stream.iterate(&Date.add(&1, 31))
          |> Stream.take_while(&(Date.compare(&1, filters.to) != :gt))

        stream =
          Stream.flat_map(chunks, fn from ->
            to = Rollup.min_date(Date.add(from, 30), filters.to)
            rows = Query.run(ctx, fn -> Query.detail_rows(ctx, q, from, to) end)
            Enum.map(rows, &detail_row(&1, apps, ctx.financial?, filters.currency))
          end)

        {:ok, Stream.reject(stream, &is_nil/1)}
    end
  end

  defp detail_row(row, apps, financial?, currency) do
    if financial? and not is_nil(currency) and row.currency != currency and row.currency != "" do
      nil
    else
      base = [
        row.date,
        row.app_id,
        Map.get(apps, row.app_id),
        row.country,
        row.platform,
        row.store,
        row.kind,
        row.units,
        row.gross,
        row.refund_units,
        row.tx
      ]

      if financial?,
        do:
          encode_row(
            base ++ [row.currency, amount(row.proceeds), amount(row.customer_total), amount(row.refund_proceeds)]
          ),
        else: encode_row(base)
    end
  end

  defp insight_stream(actor, filters) do
    Stream.resource(
      fn -> 0 end,
      fn
        :done ->
          {:halt, :done}

        offset ->
          page = Insights.list(actor, state: Insights.states(), since: filters.from, limit: 200, offset: offset)
          visible = Enum.filter(page, &visible?(&1, filters))
          next = if length(page) < 200, do: :done, else: offset + 200
          {Enum.map(visible, &insight_row/1), next}
      end,
      fn _ -> :ok end
    )
  end

  defp visible?(insight, filters) do
    Date.compare(insight.period_start, filters.to) != :gt and
      (is_nil(filters.app_ids) or insight.app_id in filters.app_ids)
  end

  defp insight_row(i) do
    encode_row([
      i.period_start,
      i.period_end,
      i.app_name,
      i.store,
      i.kind,
      i.metric,
      i.severity,
      i.confidence,
      i.state,
      ratio(i.change_pct),
      number_cell(i.observed_value),
      number_cell(i.baseline_value),
      i.currency,
      i.sample_size,
      i.release_version
    ])
  end

  defp number_cell(%Decimal{} = value), do: amount(value)
  defp number_cell(value) when is_float(value), do: ratio(value)
  defp number_cell(value), do: value

  # ------------------------------------------------------------------------------------------------ cell values

  # Ratios as plain decimals with at most six places (never scientific notation).
  defp ratio(nil), do: nil

  defp ratio(value) when is_number(value),
    do: (value * 1.0) |> Decimal.from_float() |> Decimal.round(6) |> Decimal.normalize()

  defp rating(nil), do: nil
  defp rating(value), do: (value * 1.0) |> Decimal.from_float() |> Decimal.round(2) |> Decimal.normalize()

  # Amounts with at least two and at most four decimals.
  defp amount(nil), do: nil

  defp amount(%Decimal{} = value) do
    normalized = value |> Decimal.round(4) |> Decimal.normalize()
    if normalized.exp > -2, do: Decimal.round(normalized, 2), else: normalized
  end

  # ------------------------------------------------------------------------------------------------ csv encoding

  @doc """
  One CSV line (iodata ending in CRLF). Numbers, `Decimal`s, dates and atoms are rendered as plain text, `nil` as an
  empty cell; strings are quoted when needed and protected against formula injection.

      iex> ReviewRelay.Sales.Export.encode_row(["a", "b,c", nil, 3, "=SUM(A1)"]) |> IO.iodata_to_binary()
      "a,\\"b,c\\",,3,'=SUM(A1)\\r\\n"
  """
  @spec encode_row([term()]) :: iodata()
  def encode_row(cells), do: [Enum.intersperse(Enum.map(cells, &cell/1), ?,), "\r\n"]

  defp cell(nil), do: ""
  defp cell(%Decimal{} = value), do: Decimal.to_string(value, :normal)
  defp cell(%Date{} = value), do: Date.to_iso8601(value)
  defp cell(%DateTime{} = value), do: DateTime.to_iso8601(value)
  defp cell(value) when is_integer(value), do: Integer.to_string(value)
  defp cell(value) when is_float(value), do: :erlang.float_to_binary(value, [{:decimals, 6}, :compact])
  defp cell(value) when is_atom(value), do: Atom.to_string(value)
  defp cell(value) when is_binary(value), do: quote_text(protect(value))
  defp cell(value), do: quote_text(inspect(value))

  defp protect(<<first, _::binary>> = text) when first in [?=, ?+, ?-, ?@, ?\t, ?\r], do: "'" <> text
  defp protect(text), do: text

  defp quote_text(text) do
    if String.contains?(text, [",", "\"", "\n", "\r"]),
      do: [?", String.replace(text, "\"", "\"\""), ?"],
      else: text
  end

  defp parse_kind(kind) when kind in @kinds, do: {:ok, kind}

  defp parse_kind(kind) when is_binary(kind) do
    case Enum.find(@kinds, &(Atom.to_string(&1) == kind)) do
      nil -> unknown_kind()
      found -> {:ok, found}
    end
  end

  defp parse_kind(_), do: unknown_kind()

  defp unknown_kind, do: {:error, UserError.new("Unbekannte Exportart.", "Unknown export type.")}

  defp authorize(actor, kind) do
    if financial_kind?(kind) and not Access.financial?(actor), do: {:error, forbidden()}, else: :ok
  end

  defp forbidden, do: UserError.new("Dafür fehlt die Berechtigung.", "You do not have permission for this export.")
end
