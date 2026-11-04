defmodule ReviewRelay.Sales.Export do
  @moduledoc """
  CSV export of the sales views. **Owner: intelligence agent (3). Consumer: UI agent (`GET /api/sales/export`, the
  controller audits `sales.exported`).** Stub: valid kinds return a header-only CSV; the CSV encoding and the column
  lists are final.

  ## Contract

  * `csv_stream/3` builds on `Sales.Metrics`/`Combined` (so access scope, financial protection, currency rules and
    "no data is not zero" apply unchanged) and returns `{:ok, stream, filename}`; `stream` yields iodata lines (each
    ends with `"\\r\\n"`), starting with the header. Large ranges are produced lazily bucket by bucket.
  * `kind` is one of `kinds/0` (atom or string). Unknown kind: `{:error, UserError}`. `:payouts` and every money column
    need a financial actor – otherwise `:payouts` is `{:error, UserError}` and the money columns are **not exported**
    (the header lacks them).
  * Money is exported **per currency, one row per bucket and currency** (long format, `currency` + amount columns),
    amounts as plain decimal strings (`"12.50"`, no thousands separators, no symbols). Counts that are `nil`
    ("no data") export as an **empty cell**, never `0`.
  * Dates are ISO 8601 Pacific report days. Ratios are plain decimals (`0.0345`), not percent strings.
  * Cells are encoded by `encode_row/1`: RFC 4180 quoting, and text starting with `=`, `+`, `-`, `@`, tab or CR is
    prefixed with `'` (CSV/formula injection through product titles).
  * Filename: `filename/2`, e.g. `sales-daily-2026-10-05_2026-11-03.csv`.
  """

  alias ReviewRelay.Actor
  alias ReviewRelay.Sales.Filters
  alias ReviewRelay.UserError

  @kinds ~w(daily countries platforms products funnel combined payouts)a
  @counts ~w(downloads first_downloads redownloads updates impressions page_views units_sold refund_units transactions)
  @money ~w(currency proceeds revenue refund_proceeds)

  @type kind :: :daily | :countries | :platforms | :products | :funnel | :combined | :payouts

  @doc "Export kinds."
  @spec kinds() :: [kind()]
  def kinds, do: @kinds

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
  def columns(:daily, financial?), do: ["date", "period_end"] ++ @counts ++ if(financial?, do: @money, else: [])

  def columns(:countries, financial?),
    do: ["country"] ++ @counts ++ ["share_of_downloads"] ++ if(financial?, do: @money, else: [])

  def columns(:platforms, financial?),
    do: ["platform"] ++ @counts ++ ["share_of_downloads"] ++ if(financial?, do: @money, else: [])

  def columns(:products, financial?),
    do:
      ["sku", "apple_identifier", "title", "kind", "parent_sku", "app"] ++
        @counts ++ ["share_of_downloads"] ++ if(financial?, do: @money, else: [])

  def columns(:funnel, _financial?),
    do: ~w(date period_end impressions page_views first_downloads redownloads view_rate download_rate)

  def columns(:combined, financial?) do
    base = ~w(date period_end downloads review_count avg_rating negative_reviews releases)
    base ++ if(financial?, do: ["currency", "proceeds"], else: [])
  end

  def columns(:payouts, _financial?), do: ~w(fiscal_month currency earnings returns quantity regions)

  @doc """
  File name for an export.

      iex> f = %{from: ~D[2026-10-05], to: ~D[2026-11-03]}
      iex> ReviewRelay.Sales.Export.filename(:countries, f)
      "sales-countries-2026-10-05_2026-11-03.csv"
  """
  @spec filename(kind(), %{from: Date.t(), to: Date.t()}) :: String.t()
  def filename(kind, %{from: from, to: to}), do: "sales-#{kind}-#{Date.to_iso8601(from)}_#{Date.to_iso8601(to)}.csv"

  @doc """
  CSV for `kind` and `filters`. Stub: header only (no rows are invented).
  """
  @spec csv_stream(Actor.t(), kind() | String.t(), Filters.t()) ::
          {:ok, Enumerable.t(), String.t()} | {:error, UserError.t()}
  def csv_stream(actor, kind, filters) do
    with {:ok, kind} <- parse_kind(kind),
         :ok <- authorize(actor, kind) do
      header = encode_row(columns(kind, financial?(actor)))
      {:ok, [header], filename(kind, filters)}
    end
  end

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
  defp cell(value) when is_float(value), do: Float.to_string(value)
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
    if financial_kind?(kind) and not financial?(actor),
      do: {:error, UserError.new("Dafür fehlt die Berechtigung.", "You do not have permission for this export.")},
      else: :ok
  end

  # Stub-time check; the owner replaces it with `ReviewRelay.Sales.Access.financial?/1`.
  defp financial?(actor), do: is_map(actor) and Map.get(actor, :financial?) == true
end
