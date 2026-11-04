defmodule ReviewRelay.Sales.Apple.TSV do
  @moduledoc """
  Strict, pure helpers shared by the Apple report parsers (Sales, Subscription, Finance, Analytics).

  Reports are tab separated with a header line. Columns are addressed **by normalised header name** (lower case,
  every run of non-alphanumeric characters is one space: `"Currency of Proceeds"` is `"currency of proceeds"`), so a
  different column order or extra columns never matter, while a **missing required column fails the whole report**
  (`{:error, {:invalid_report, "missing column ..."}}`): nothing is guessed. All error details are our own English
  texts (safe for `last_error`), never report content beyond a column name or a line number.
  """

  @type row :: %{String.t() => String.t()}
  @type invalid :: {:invalid_report, String.t()}

  @doc "Normalised header name."
  @spec norm(String.t()) :: String.t()
  def norm(name) when is_binary(name) do
    name |> String.downcase() |> String.replace(~r/[^a-z0-9]+/u, " ") |> String.trim()
  end

  @doc """
  Parses `body` into rows keyed by normalised header name.

  Returns `{:ok, %{headers: [normalised names], rows: [row]}}`. Lines without any content are skipped; a row with
  fewer cells than headers is padded with empty cells; a row with more non-empty cells than headers is malformed.
  """
  @spec parse(binary()) :: {:ok, %{headers: [String.t()], rows: [row()]}} | {:error, invalid()}
  def parse(body) when is_binary(body) do
    body = body |> strip_bom() |> strip_nul()

    with :ok <- check_utf8(body),
         [header_line | lines] <- body |> String.split(["\r\n", "\n", "\r"]) |> drop_leading_blank(),
         headers = header_line |> String.split("\t") |> Enum.map(&norm/1),
         :ok <- check_headers(headers) do
      build_rows(lines, headers)
    else
      [] -> {:error, {:invalid_report, "the report is empty"}}
      {:error, _} = error -> error
    end
  end

  def parse(_), do: {:error, {:invalid_report, "the report is empty"}}

  @doc "Fails with `missing column ...` unless every required (normalised) column is among `headers`."
  @spec require_columns([String.t()], [String.t()]) :: :ok | {:error, invalid()}
  def require_columns(headers, required) do
    case Enum.reject(required, &(&1 in headers)) do
      [] -> :ok
      missing -> {:error, {:invalid_report, "missing column " <> Enum.join(missing, ", ")}}
    end
  end

  @doc "Trimmed cell, `nil` when blank."
  @spec text(row(), String.t()) :: String.t() | nil
  def text(row, column) do
    case Map.get(row, column) do
      nil -> nil
      value -> value |> String.trim() |> blank_to_nil()
    end
  end

  @doc "Integer cell (3, -1, 4.0); a blank cell is `{:ok, value}` only when `blank: value` is given, otherwise invalid."
  @spec int(row(), String.t(), keyword()) :: {:ok, integer() | nil} | {:error, invalid()}
  def int(row, column, opts \\ []) do
    case text(row, column) do
      nil -> blank(opts, column)
      value -> parse_int(value, column)
    end
  end

  @doc "Decimal cell (0.70, -1.5), `{:ok, nil}` when blank."
  @spec decimal(row(), String.t()) :: {:ok, Decimal.t() | nil} | {:error, invalid()}
  def decimal(row, column) do
    case text(row, column) do
      nil -> {:ok, nil}
      value -> parse_decimal(value, column)
    end
  end

  @doc "Date cell in `MM/DD/YYYY` or `YYYY-MM-DD`."
  @spec date(row(), String.t()) :: {:ok, Date.t()} | {:error, invalid()}
  def date(row, column) do
    case text(row, column) do
      nil -> {:error, {:invalid_report, "empty date in column #{column}"}}
      value -> parse_date(value, column)
    end
  end

  @doc "Like `date/2`, `{:ok, nil}` when blank."
  @spec optional_date(row(), String.t()) :: {:ok, Date.t() | nil} | {:error, invalid()}
  def optional_date(row, column) do
    if text(row, column), do: date(row, column), else: {:ok, nil}
  end

  @doc "Currency code (3 letters) or `nil`; anything else is invalid."
  @spec currency(row(), String.t()) :: {:ok, String.t() | nil} | {:error, invalid()}
  def currency(row, column) do
    case text(row, column) do
      nil ->
        {:ok, nil}

      value ->
        code = String.upcase(value)

        if Regex.match?(~r/\A[A-Z]{3}\z/, code),
          do: {:ok, code},
          else: {:error, {:invalid_report, "invalid currency code in column #{column}"}}
    end
  end

  @doc """
  Runs `fun` on every row and collects the results; the first error stops with the line number added
  (`line` counts the file lines, the header is line 1).
  """
  @spec map_rows([row()], (row() -> {:ok, term()} | {:error, invalid()})) :: {:ok, [term()]} | {:error, invalid()}
  def map_rows(rows, fun) do
    rows
    |> Enum.with_index(2)
    |> Enum.reduce_while({:ok, []}, fn {row, line}, {:ok, acc} ->
      case fun.(row) do
        {:ok, value} -> {:cont, {:ok, [value | acc]}}
        {:error, {:invalid_report, detail}} -> {:halt, {:error, {:invalid_report, "#{detail} (line #{line})"}}}
      end
    end)
    |> case do
      {:ok, values} -> {:ok, Enum.reverse(values)}
      error -> error
    end
  end

  @doc """
  Merges rows with an equal key (in order of first appearance): `merge_fun.(first, later)` combines two rows.
  """
  @spec merge_by_key([map()], (map() -> term()), (map(), map() -> map())) :: [map()]
  def merge_by_key(rows, key_fun, merge_fun) do
    {order, by_key} =
      Enum.reduce(rows, {[], %{}}, fn row, {order, by_key} ->
        key = key_fun.(row)

        case by_key do
          %{^key => first} -> {order, Map.put(by_key, key, merge_fun.(first, row))}
          _ -> {[key | order], Map.put(by_key, key, row)}
        end
      end)

    order |> Enum.reverse() |> Enum.map(&Map.fetch!(by_key, &1))
  end

  @doc "SHA-256 (hex, lower case) of the parts joined with the unit separator; `nil` parts count as empty."
  @spec key(String.t(), [term()]) :: String.t()
  def key(prefix, parts) do
    data = Enum.map_join([prefix | parts], <<31>>, &key_part/1)
    :sha256 |> :crypto.hash(data) |> Base.encode16(case: :lower)
  end

  defp key_part(nil), do: ""
  defp key_part(%Date{} = date), do: Date.to_iso8601(date)
  defp key_part(%Decimal{} = decimal), do: decimal |> Decimal.normalize() |> Decimal.to_string(:normal)
  defp key_part(value) when is_binary(value), do: value
  defp key_part(value), do: to_string(value)

  # ------------------------------------------------------------------------------------------------ internals

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  defp strip_bom(<<0xEF, 0xBB, 0xBF, rest::binary>>), do: rest
  defp strip_bom(body), do: body

  # PostgreSQL text cannot hold NUL bytes: one stray byte would make the whole day impossible to import.
  defp strip_nul(body), do: if(:binary.match(body, <<0>>) == :nomatch, do: body, else: String.replace(body, <<0>>, ""))

  defp check_utf8(body) do
    if String.valid?(body), do: :ok, else: {:error, {:invalid_report, "the report is not valid UTF-8 text"}}
  end

  defp drop_leading_blank(lines), do: Enum.drop_while(lines, &(String.trim(&1) == ""))

  defp check_headers(headers) do
    if Enum.all?(headers, &(&1 == "")) or "" in Enum.take(headers, 1),
      do: {:error, {:invalid_report, "the header line is empty"}},
      else: :ok
  end

  defp build_rows(lines, headers) do
    width = length(headers)

    lines
    |> Enum.with_index(2)
    |> Enum.reject(fn {line, _} -> String.trim(line) == "" end)
    |> Enum.reduce_while({:ok, []}, fn {line, number}, {:ok, acc} ->
      case cells(line, width) do
        {:ok, cells} -> {:cont, {:ok, [headers |> pairs(cells) |> Map.new() | acc]}}
        :error -> {:halt, {:error, {:invalid_report, "malformed row (line #{number})"}}}
      end
    end)
    |> case do
      {:ok, rows} -> {:ok, %{headers: headers, rows: Enum.reverse(rows)}}
      error -> error
    end
  end

  defp cells(line, width) do
    cells = String.split(line, "\t")
    count = length(cells)

    cond do
      count == width ->
        {:ok, cells}

      count < width ->
        {:ok, cells ++ List.duplicate("", width - count)}

      true ->
        {head, extra} = Enum.split(cells, width)
        if Enum.all?(extra, &(String.trim(&1) == "")), do: {:ok, head}, else: :error
    end
  end

  # Reversed so that the first column wins in `Map.new/1` when a header occurs twice.
  defp pairs(headers, cells) do
    headers
    |> Enum.zip(cells)
    |> Enum.reverse()
  end

  defp blank(opts, column) do
    case Keyword.fetch(opts, :blank) do
      {:ok, value} -> {:ok, value}
      :error -> {:error, {:invalid_report, "empty number in column #{column}"}}
    end
  end

  # Bounds keep absurd values (database overflow, huge exponents that would allocate gigabytes when printed) out of
  # the importer: the report is refused as invalid instead of failing half-way.
  @max_int 1_000_000_000
  @max_decimal Decimal.new(100_000)

  defp parse_int(value, column) do
    case Integer.parse(value) do
      {int, rest} when rest in ["", ".0"] and abs(int) <= @max_int ->
        {:ok, int}

      _ ->
        {:error, {:invalid_report, "invalid number in column #{column}"}}
    end
  end

  defp parse_decimal(value, column) do
    case Decimal.parse(value) do
      {%Decimal{coef: coef, exp: exp} = decimal, ""} when is_integer(coef) and exp >= -8 and exp <= 8 ->
        if Decimal.lt?(Decimal.abs(decimal), @max_decimal),
          do: {:ok, decimal},
          else: {:error, {:invalid_report, "invalid decimal in column #{column}"}}

      _ ->
        {:error, {:invalid_report, "invalid decimal in column #{column}"}}
    end
  end

  defp parse_date(value, column) do
    result =
      case String.split(value, ["/", "-"]) do
        [month, day, year] when byte_size(year) == 4 -> Date.new(to_int(year), to_int(month), to_int(day))
        [year, month, day] when byte_size(year) == 4 -> Date.new(to_int(year), to_int(month), to_int(day))
        _ -> :error
      end

    case result do
      {:ok, date} -> {:ok, date}
      _ -> {:error, {:invalid_report, "invalid date in column #{column}"}}
    end
  end

  defp to_int(text) do
    case Integer.parse(text) do
      {int, ""} -> int
      _ -> 0
    end
  end
end
