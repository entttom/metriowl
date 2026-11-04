defmodule ReviewRelay.Sales.Google.CSV do
  @moduledoc """
  Strict, pure CSV reading for the Google Play bulk reports (no database, no HTTP).

  ## Encoding

  Play Console exports `stats/installs` as **UTF-16LE with a byte order mark**; the sales and earnings reports are
  UTF-8 (some exports carry a UTF-8 BOM). `decode/1` therefore detects, in this order: UTF-16LE BOM (`FF FE`), UTF-16BE
  BOM (`FE FF`), UTF-8 BOM, UTF-16 without BOM (a NUL after the first two ASCII characters), otherwise UTF-8. The
  result must be valid UTF-8, NUL bytes are removed (PostgreSQL text cannot hold them) and a body that is not valid text
  is refused. The exact encoding of each report type is documented in `docs/SALES.md` (UNVERIFIED parts are marked).

  ## Format

  RFC 4180 with the delimiter detected from the header line (`,` by default, also `\\t` or `;`): fields may be quoted
  with `"`, a quote inside is written `""`, quoted fields may contain delimiters and line breaks, lines end with `\\n`,
  `\\r\\n` or `\\r`, blank lines are skipped. Columns are addressed by **normalised header name** exactly like
  `Sales.Apple.TSV` (`"Amount (Merchant Currency)"` is `"amount merchant currency"`), so order and extra columns do not
  matter; the cell accessors (`text/2`, `int/3`, `decimal/2`, `date/2` ...) are those of `Sales.Apple.TSV` (this module
  returns the same row shape) plus `money/2` for amounts with thousands separators.

  ## Limits

  A report with more than `max_rows` records (default 600 000), a field longer than 64 KiB, an unterminated quote or a
  row with more non-empty cells than headers is refused as a whole (`{:error, {:invalid_report, detail}}`); the
  details are our own English texts without report content.
  """

  alias ReviewRelay.Sales.Apple.TSV

  @max_rows 600_000
  @max_field 65_536
  @max_amount Decimal.new(1_000_000_000)

  @type row :: TSV.row()

  @doc "Decodes UTF-16LE/BE, UTF-8 with or without BOM into plain UTF-8 text (NUL bytes removed)."
  @spec decode(binary()) :: {:ok, String.t()} | {:error, TSV.invalid()}
  def decode(<<0xFF, 0xFE, rest::binary>>), do: utf16(rest, :little)
  def decode(<<0xFE, 0xFF, rest::binary>>), do: utf16(rest, :big)
  def decode(<<0xEF, 0xBB, 0xBF, rest::binary>>), do: utf8(rest)
  def decode(<<a, 0, b, 0, _::binary>> = body) when a != 0 and b != 0, do: utf16(body, :little)
  def decode(<<0, a, 0, b, _::binary>> = body) when a != 0 and b != 0, do: utf16(body, :big)
  def decode(body) when is_binary(body), do: utf8(body)
  def decode(_), do: {:error, {:invalid_report, "the report is empty"}}

  defp utf16(body, endian) do
    case :unicode.characters_to_binary(body, {:utf16, endian}, :utf8) do
      text when is_binary(text) -> utf8(text)
      _ -> {:error, {:invalid_report, "the report is not valid UTF-16 text"}}
    end
  end

  defp utf8(text) do
    text = strip_nul(text)
    if String.valid?(text), do: {:ok, text}, else: {:error, {:invalid_report, "the report is not valid UTF-8 text"}}
  end

  defp strip_nul(text), do: if(:binary.match(text, <<0>>) == :nomatch, do: text, else: String.replace(text, <<0>>, ""))

  @doc """
  Parses `body` (any supported encoding). Returns `{:ok, %{headers: [normalised names], rows: Enumerable of maps,
  count: n}}`. Options: `max_rows`.
  """
  @spec parse(binary(), keyword()) ::
          {:ok, %{headers: [String.t()], rows: Enumerable.t(), count: non_neg_integer()}} | {:error, TSV.invalid()}
  def parse(body, opts \\ []) do
    max_rows = Keyword.get(opts, :max_rows, @max_rows)

    with {:ok, text} <- decode(body),
         text = String.trim_leading(text),
         {:ok, [header | records]} <- records(text, delimiter(text), max_rows),
         headers = Enum.map(header, &TSV.norm/1),
         :ok <- check_headers(headers),
         {:ok, records} <- fit(records, length(headers)) do
      {:ok,
       %{
         headers: headers,
         rows: Stream.map(records, &Map.new(Enum.reverse(Enum.zip(headers, &1)))),
         count: length(records)
       }}
    else
      {:ok, []} -> {:error, {:invalid_report, "the report is empty"}}
      {:error, _} = error -> error
    end
  end

  defp check_headers(headers) do
    if Enum.all?(headers, &(&1 == "")) or hd(headers) == "",
      do: {:error, {:invalid_report, "the header line is empty"}},
      else: :ok
  end

  # Cells are padded to the header width; a row with more non-empty cells than headers is malformed.
  defp fit(records, width) do
    records
    |> Enum.with_index(2)
    |> Enum.reduce_while({:ok, []}, fn {cells, number}, {:ok, acc} ->
      case fit_row(cells, length(cells), width) do
        {:ok, row} -> {:cont, {:ok, [row | acc]}}
        :error -> {:halt, {:error, {:invalid_report, "malformed row (record #{number})"}}}
      end
    end)
    |> case do
      {:ok, rows} -> {:ok, Enum.reverse(rows)}
      error -> error
    end
  end

  defp fit_row(cells, count, width) when count == width, do: {:ok, cells}
  defp fit_row(cells, count, width) when count < width, do: {:ok, cells ++ List.duplicate("", width - count)}

  defp fit_row(cells, _count, width) do
    {head, extra} = Enum.split(cells, width)
    if Enum.all?(extra, &(String.trim(&1) == "")), do: {:ok, head}, else: :error
  end

  # ------------------------------------------------------------------------------------------------ delimiter

  defp delimiter(text) do
    line = text |> String.split(["\r\n", "\n", "\r"], parts: 2) |> hd()

    [",", "\t", ";"]
    |> Enum.map(fn d -> {length(:binary.matches(line, d)), d} end)
    |> Enum.max_by(&elem(&1, 0))
    |> case do
      {0, _} -> ","
      {_, d} -> d
    end
  end

  # ------------------------------------------------------------------------------------------------ records

  defp records(text, delim, max_rows) do
    size = byte_size(text)

    case field(text, 0, size, delim, [], [], 0, max_rows) do
      {:ok, rows} -> {:ok, Enum.reverse(rows)}
      {:error, _} = error -> error
    end
  end

  # Start of a field at `pos`. `cells` are the finished cells of the current record (reversed), `rows` the records.
  defp field(_data, pos, size, _d, cells, rows, _count, _max) when pos >= size do
    case cells do
      [] -> {:ok, rows}
      _ -> {:ok, drop_blank([Enum.reverse(["" | cells]) | rows])}
    end
  end

  defp field(data, pos, size, d, cells, rows, count, max) do
    case :binary.at(data, pos) do
      ?" -> quoted(data, pos + 1, size, d, cells, rows, count, max, [])
      _ -> unquoted(data, pos, size, d, cells, rows, count, max)
    end
  end

  defp unquoted(data, pos, size, d, cells, rows, count, max) do
    stop = next_stop(data, pos, size, d)
    value = binary_part(data, pos, stop - pos)

    if byte_size(value) > @max_field,
      do: {:error, {:invalid_report, "a field is too long"}},
      else: terminate(data, stop, size, d, [value | cells], rows, count, max)
  end

  defp next_stop(data, pos, size, d) do
    case :binary.match(data, [d, "\n", "\r"], scope: {pos, size - pos}) do
      {at, _} -> at
      :nomatch -> size
    end
  end

  defp quoted(data, pos, size, d, cells, rows, count, max, acc) do
    case :binary.match(data, "\"", scope: {pos, size - pos}) do
      :nomatch ->
        {:error, {:invalid_report, "unterminated quote"}}

      {at, _} ->
        acc = [binary_part(data, pos, at - pos) | acc]

        if at + 1 < size and :binary.at(data, at + 1) == ?",
          do: quoted(data, at + 2, size, d, cells, rows, count, max, ["\"" | acc]),
          else: quote_closed(data, at, size, d, cells, rows, count, max, acc)
    end
  end

  defp quote_closed(data, at, size, d, cells, rows, count, max, acc) do
    value = acc |> Enum.reverse() |> IO.iodata_to_binary()

    cond do
      byte_size(value) > @max_field -> {:error, {:invalid_report, "a field is too long"}}
      at + 1 >= size -> terminate(data, size, size, d, [value | cells], rows, count, max)
      true -> after_quote(data, at + 1, size, d, [value | cells], rows, count, max)
    end
  end

  defp after_quote(data, pos, size, d, cells, rows, count, max) do
    byte = :binary.at(data, pos)

    if <<byte>> == d or byte in [?\n, ?\r],
      do: terminate(data, pos, size, d, cells, rows, count, max),
      else: {:error, {:invalid_report, "unexpected character after a quoted field"}}
  end

  # `pos` is at the delimiter / line break that ends the field, or at the end of the data.
  defp terminate(_data, pos, size, _d, cells, rows, count, max) when pos >= size do
    if count + 1 > max + 1,
      do: {:error, {:invalid_report, "the report has too many rows"}},
      else: {:ok, drop_blank([Enum.reverse(cells) | rows])}
  end

  defp terminate(data, pos, size, d, cells, rows, count, max) do
    byte = :binary.at(data, pos)

    if <<byte>> == d do
      field(data, pos + 1, size, d, cells, rows, count, max)
    else
      next = if byte == ?\r and pos + 1 < size and :binary.at(data, pos + 1) == ?\n, do: pos + 2, else: pos + 1
      finish_record(data, next, size, d, Enum.reverse(cells), rows, count, max)
    end
  end

  defp finish_record(data, pos, size, d, record, rows, count, max) do
    cond do
      blank?(record) -> field(data, pos, size, d, [], rows, count, max)
      count + 1 > max + 1 -> {:error, {:invalid_report, "the report has too many rows"}}
      true -> field(data, pos, size, d, [], [record | rows], count + 1, max)
    end
  end

  # The last record at the end of the data has no line break: apply the same blank/limit rules.
  defp drop_blank([record | rest]), do: if(blank?(record), do: rest, else: [record | rest])

  defp blank?([cell]), do: String.trim(cell) == ""
  defp blank?(_), do: false

  # ------------------------------------------------------------------------------------------------ cells

  defdelegate norm(name), to: TSV
  defdelegate text(row, column), to: TSV
  defdelegate require_columns(headers, required), to: TSV
  defdelegate currency(row, column), to: TSV
  defdelegate map_rows(rows, fun), to: TSV
  defdelegate key(prefix, parts), to: TSV

  @doc "Integer cell, see `Sales.Apple.TSV.int/3`."
  @spec int(row(), String.t(), keyword()) :: {:ok, integer() | nil} | {:error, TSV.invalid()}
  def int(row, column, opts \\ []), do: TSV.int(row, column, opts)

  @doc """
  Amount cell: plain (`12.34`, `-0.99`) or with comma thousands separators (`1,234.56`); `{:ok, nil}` when blank.
  A comma that is not a thousands separator (`12,5`) is refused rather than guessed. Magnitude below 1 000 000 000,
  at most 8 decimal places.
  """
  @spec money(row(), String.t()) :: {:ok, Decimal.t() | nil} | {:error, TSV.invalid()}
  def money(row, column) do
    case TSV.text(row, column) do
      nil -> {:ok, nil}
      value -> parse_money(value, column)
    end
  end

  defp parse_money(value, column) do
    cleaned =
      if Regex.match?(~r/\A[-+]?\d{1,3}(,\d{3})+(\.\d+)?\z/, value),
        do: String.replace(value, ",", ""),
        else: value

    case Decimal.parse(cleaned) do
      {%Decimal{coef: coef, exp: exp} = decimal, ""} when is_integer(coef) and exp >= -8 and exp <= 8 ->
        if Decimal.lt?(Decimal.abs(decimal), @max_amount),
          do: {:ok, decimal},
          else: {:error, {:invalid_report, "invalid amount in column #{column}"}}

      _ ->
        {:error, {:invalid_report, "invalid amount in column #{column}"}}
    end
  end

  @months ~w(jan feb mar apr may jun jul aug sep oct nov dec)

  @doc """
  Date cell: `YYYY-MM-DD`, `MM/DD/YYYY` or `Mon D, YYYY` (`Oct 31, 2024`). Anything else is refused.
  """
  @spec date(row(), String.t()) :: {:ok, Date.t()} | {:error, TSV.invalid()}
  def date(row, column) do
    case TSV.text(row, column) do
      nil -> {:error, {:invalid_report, "empty date in column #{column}"}}
      value -> parse_date(value, column)
    end
  end

  defp parse_date(value, column) do
    result =
      case Regex.run(~r/\A([A-Za-z]{3})[a-z]*\.?\s+(\d{1,2}),?\s+(\d{4})\z/, value) do
        [_, month, day, year] -> named_date(month, day, year)
        nil -> TSV.date(%{"d" => value}, "d") |> unwrap()
      end

    case result do
      {:ok, date} -> {:ok, date}
      _ -> {:error, {:invalid_report, "invalid date in column #{column}"}}
    end
  end

  defp unwrap({:ok, date}), do: {:ok, date}
  defp unwrap(_), do: :error

  defp named_date(month, day, year) do
    case Enum.find_index(@months, &(&1 == String.downcase(month))) do
      nil -> :error
      index -> Date.new(String.to_integer(year), index + 1, String.to_integer(day))
    end
  end
end
