defmodule ReviewRelay.Sales.FX.Parser do
  @moduledoc """
  Pure parsers for the ECB euro foreign exchange reference rates (`ReviewRelay.Sales.FX.Fetch`).

  * `parse_xml/1` – the daily/90-day feed (`eurofxref-hist-90d.xml`): a `gesmes:Envelope` with
    `<Cube time="YYYY-MM-DD">` blocks holding `<Cube currency="USD" rate="1.0812"/>` entries.
  * `parse_csv/1` – the full history (`eurofxref.csv` inside `eurofxref-hist.zip`): a header
    `Date,USD,JPY,…` and one line per day; currencies without a rate on that day carry `N/A` or nothing.
  * `unzip_csv/2` – extracts the CSV from the history ZIP in memory, refusing entries above a size limit.

  Strict about structure (no envelope or header means an error, so a broken download never replaces data),
  tolerant about single values: unknown or invalid dates, currency codes and rates (`N/A`, empty, `0`, negative,
  absurdly large) are skipped. The XML is scanned with fixed patterns instead of an XML parser, so no entities,
  DTDs or atoms are ever created from the response. Rows are `%{date: Date, currency: "USD", rate: Decimal}`,
  unique per `{date, currency}` (the last value wins) and sorted by date and currency.
  """

  @type row :: %{date: Date.t(), currency: String.t(), rate: Decimal.t()}

  # Column `numeric(18,8)`: at most 10 digits before the decimal point.
  @max_rate Decimal.new("9999999999")
  @scale 8

  @cube ~r/<Cube\b([^>]*)>/
  @attribute ~r/\b(time|currency|rate)\s*=\s*["']([^"']*)["']/

  @doc "Parses the ECB XML feed. `{:ok, [row]}` or `{:error, :invalid}`."
  @spec parse_xml(binary()) :: {:ok, [row()]} | {:error, :invalid}
  def parse_xml(body) when is_binary(body) do
    if String.valid?(body) and String.contains?(body, "Envelope") and String.contains?(body, "<Cube") do
      {rows, _date} =
        @cube
        |> Regex.scan(body, capture: :all_but_first)
        |> Enum.reduce({[], nil}, fn [attributes], {rows, date} -> cube(attributes, rows, date) end)

      finish(rows)
    else
      {:error, :invalid}
    end
  end

  def parse_xml(_), do: {:error, :invalid}

  defp cube(attributes, rows, date) do
    attrs =
      @attribute
      |> Regex.scan(attributes, capture: :all_but_first)
      |> Map.new(fn [name, value] -> {name, value} end)

    cond do
      Map.has_key?(attrs, "time") ->
        {rows, parse_date(attrs["time"])}

      Map.has_key?(attrs, "currency") ->
        {add_row(rows, date, attrs["currency"], attrs["rate"]), date}

      true ->
        {rows, date}
    end
  end

  @doc "Parses the ECB history CSV. `{:ok, [row]}` or `{:error, :invalid}`."
  @spec parse_csv(binary()) :: {:ok, [row()]} | {:error, :invalid}
  def parse_csv(body) when is_binary(body) do
    lines = body |> String.replace_prefix("﻿", "") |> String.split(~r/\r?\n/, trim: true)

    with true <- String.valid?(body),
         [header | lines] <- lines,
         [first | currencies] <- split(header),
         "date" <- String.downcase(first) do
      currencies = Enum.map(currencies, &currency/1)

      lines
      |> Enum.reduce([], fn line, rows ->
        case split(line) do
          [day | values] -> csv_row(rows, parse_date(day), currencies, values)
          _ -> rows
        end
      end)
      |> finish()
    else
      _ -> {:error, :invalid}
    end
  end

  def parse_csv(_), do: {:error, :invalid}

  defp csv_row(rows, nil, _currencies, _values), do: rows

  defp csv_row(rows, date, currencies, values) do
    currencies
    |> Enum.zip(values)
    |> Enum.reduce(rows, fn {code, value}, rows -> add_row(rows, date, code, value) end)
  end

  defp split(line), do: line |> String.split(",") |> Enum.map(&String.trim/1)

  @doc """
  Extracts the first `.csv` entry of a ZIP archive in memory. Entries whose declared or actual size exceeds
  `max_bytes` are refused. `{:ok, csv}` or `{:error, :invalid | :too_large}`.
  """
  @spec unzip_csv(binary(), pos_integer()) :: {:ok, binary()} | {:error, :invalid | :too_large}
  def unzip_csv(zip, max_bytes) when is_binary(zip) and is_integer(max_bytes) do
    with {:ok, entries} <- list_zip(zip),
         {name, size} <- Enum.find(entries, :invalid, fn {name, _} -> csv_name?(name) end),
         :ok <- if(size <= max_bytes, do: :ok, else: :too_large),
         {:ok, [{_, csv}]} when byte_size(csv) <= max_bytes <- unzip(zip, name) do
      {:ok, csv}
    else
      :too_large -> {:error, :too_large}
      {:ok, [{_, _csv}]} -> {:error, :too_large}
      _ -> {:error, :invalid}
    end
  end

  defp list_zip(zip) do
    case :zip.list_dir(zip) do
      {:ok, entries} ->
        {:ok, for({:zip_file, name, info, _comment, _offset, _comp_size} <- entries, do: {name, elem(info, 1)})}

      _ ->
        :invalid
    end
  rescue
    _ -> :invalid
  end

  defp unzip(zip, name) do
    :zip.unzip(zip, [:memory, file_list: [name]])
  rescue
    _ -> :invalid
  end

  defp csv_name?(name), do: name |> to_string() |> String.downcase() |> String.ends_with?(".csv")

  # ------------------------------------------------------------------------------------------------ values

  defp add_row(rows, %Date{} = date, code, value) do
    with code when is_binary(code) <- currency(code),
         %Decimal{} = rate <- parse_rate(value) do
      [%{date: date, currency: code, rate: rate} | rows]
    else
      _ -> rows
    end
  end

  defp add_row(rows, _date, _code, _value), do: rows

  defp currency(code) when is_binary(code) do
    code = code |> String.trim() |> String.upcase()
    if Regex.match?(~r/\A[A-Z]{3}\z/, code) and code != "EUR", do: code
  end

  defp currency(_), do: nil

  defp parse_rate(value) when is_binary(value) do
    case Decimal.parse(String.trim(value)) do
      {%Decimal{coef: coef} = rate, ""} when is_integer(coef) ->
        if Decimal.gt?(rate, 0) and not Decimal.gt?(rate, @max_rate),
          do: Decimal.round(rate, @scale)

      _ ->
        nil
    end
  end

  defp parse_rate(_), do: nil

  defp parse_date(value) when is_binary(value) do
    case Date.from_iso8601(String.trim(value)) do
      {:ok, date} -> date
      _ -> nil
    end
  end

  defp parse_date(_), do: nil

  defp finish([]), do: {:error, :invalid}

  defp finish(rows) do
    rows =
      rows
      |> Enum.reverse()
      |> Map.new(&{{&1.date, &1.currency}, &1})
      |> Map.values()
      |> Enum.sort_by(&{Date.to_gregorian_days(&1.date), &1.currency})

    {:ok, rows}
  end
end
