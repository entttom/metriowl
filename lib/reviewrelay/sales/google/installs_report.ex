defmodule ReviewRelay.Sales.Google.InstallsReport do
  @moduledoc """
  Parser of the Play Console **installs statistics** (`stats/installs/installs_<package>_YYYYMM_overview.csv` and
  `…_country.csv`, one row per day, UTF-16LE with BOM). Pure. Column names are based on the public description of the
  exported statistics and are **UNVERIFIED against a live bucket**; required columns are enforced strictly.

  ## Columns (normalised header names, any order, extra columns ignored)

  Required: `Date` (`YYYY-MM-DD`) and `Package Name`; for the country file also `Country`. At least one of the metric
  columns must be present:

  | Column | measure (`sales_engagement.measure`) | meaning |
  |---|---|---|
  | `Daily User Installs` | `install_user` | users who installed the app on at least one device that day |
  | `Daily User Uninstalls` | `uninstall_user` | users who uninstalled the app from all their devices |
  | `Daily Device Installs` | `install_device` | installs on devices that day (a user with two devices counts twice) |
  | `Daily Device Uninstalls` | `uninstall_device` | uninstalls on devices |
  | `Daily Device Upgrades` | `update_device` | app updates on devices |
  | `Active Device Installs` | `active_device` | **snapshot**: devices with the app installed and active that day (not additive; overview file only) |

  `Total User Installs` (cumulative) and the install/update/uninstall *event* counts are **not imported**. Dates are
  the dates of the report, which Google documents as **Pacific time** days (UNVERIFIED). Blank cells produce no row
  (absent = no data, never 0); a literal `0` is a real zero.

  ## Rows

  `%{metric_date, package, territory, measure, count, source_type, row_key}`; `source_type` is `"overview"` (all
  countries together, `territory: nil`) or `"country"` (`territory` = upper case ISO country code, `nil` when Google
  reports none). **Overview and country rows describe the same installs: use one of the two, never add them up.**
  Duplicate rows of the same day (and country) are summed for flow measures; for `active_device` the first one wins.
  `row_key` = SHA-256 over `"gplay_installs:v1"`, source type, package, date, territory and measure.
  """

  alias ReviewRelay.Sales.Apple.TSV
  alias ReviewRelay.Sales.Google.CSV

  @measures [
    {"daily user installs", "install_user"},
    {"daily user uninstalls", "uninstall_user"},
    {"daily device installs", "install_device"},
    {"daily device uninstalls", "uninstall_device"},
    {"daily device upgrades", "update_device"},
    {"active device installs", "active_device"}
  ]

  @type row :: %{required(atom()) => term()}
  @type source_type :: String.t()

  @doc "Column to measure mapping (normalised header, measure name)."
  @spec measure_columns() :: [{String.t(), String.t()}]
  def measure_columns, do: @measures

  @doc """
  Parses a CSV body of `source_type` (`"overview"` or `"country"`). `{:ok, %{rows: [row], raw_rows: n}}` or
  `{:error, {:invalid_report, detail}}`.
  """
  @spec parse(binary(), source_type()) :: {:ok, %{rows: [row()], raw_rows: non_neg_integer()}} | {:error, TSV.invalid()}
  def parse(body, source_type) when source_type in ["overview", "country"] do
    required = ["date", "package name"] ++ if(source_type == "country", do: ["country"], else: [])

    with {:ok, %{headers: headers, rows: rows}} <- CSV.parse(body),
         :ok <- CSV.require_columns(headers, required),
         {:ok, columns} <- measure_columns_in(headers, source_type),
         {:ok, parsed} <- CSV.map_rows(rows, &row(&1, columns, source_type)) do
      {:ok, %{rows: parsed |> List.flatten() |> merge(), raw_rows: length(parsed)}}
    end
  end

  defp measure_columns_in(headers, source_type) do
    columns =
      @measures
      |> Enum.filter(fn {column, measure} ->
        column in headers and not (source_type == "country" and measure == "active_device")
      end)

    if columns == [],
      do: {:error, {:invalid_report, "no known install columns"}},
      else: {:ok, columns}
  end

  defp row(raw, columns, source_type) do
    with {:ok, date} <- CSV.date(raw, "date"),
         {:ok, package} <- package(raw),
         {:ok, counts} <- counts(raw, columns) do
      territory = if source_type == "country", do: territory(TSV.text(raw, "country")), else: nil

      {:ok,
       for {measure, count} <- counts do
         %{
           metric_date: date,
           package: package,
           territory: territory,
           measure: measure,
           count: count,
           source_type: source_type,
           row_key: TSV.key("gplay_installs:v1", [source_type, package, date, territory, measure])
         }
       end}
    end
  end

  defp package(raw) do
    case TSV.text(raw, "package name") do
      nil -> {:error, {:invalid_report, "empty value in column package name"}}
      value -> {:ok, value}
    end
  end

  defp counts(raw, columns) do
    Enum.reduce_while(columns, {:ok, []}, fn {column, measure}, {:ok, acc} ->
      case TSV.int(raw, column, blank: nil) do
        {:ok, nil} -> {:cont, {:ok, acc}}
        {:ok, count} when count >= 0 -> {:cont, {:ok, [{measure, count} | acc]}}
        {:ok, _negative} -> {:halt, {:error, {:invalid_report, "negative number in column #{column}"}}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, list} -> {:ok, Enum.reverse(list)}
      error -> error
    end
  end

  defp territory(nil), do: nil

  defp territory(value) do
    code = String.upcase(value)
    if Regex.match?(~r/\A[A-Z]{2}\z/, code), do: code, else: nil
  end

  # Same key twice (a repeated day or country): flows add up, a snapshot keeps the first value.
  defp merge(rows) do
    TSV.merge_by_key(rows, & &1.row_key, fn first, row ->
      if first.measure == "active_device", do: first, else: %{first | count: first.count + row.count}
    end)
  end
end
