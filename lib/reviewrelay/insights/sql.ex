defmodule ReviewRelay.Insights.SQL do
  @moduledoc """
  Tenant-scoped SQL for the advanced/predictive intelligence jobs and dashboards (owner: Insights).

  The Node.js version computed these figures with hand-written aggregate SQL. They are ported 1:1 as literal,
  parameterised SQL statements (never interpolated) that run inside `run/2`: one transaction whose
  `search_path` points at the tenant schema (`tenant_<id>, public`), so unqualified table names resolve to the
  tenant's tables only. Every statement is a string literal at its call site; dynamic filters use nullable
  parameters and `= ANY($n)` arrays instead of string building.

  Rows come back as maps with string keys; numeric aggregates (`Decimal`) are normalised to integers/floats.
  """

  alias ReviewRelay.Repo

  @doc "Runs `fun` inside a transaction scoped to the tenant schema and returns its result."
  def run(tenant_id, fun) when is_function(fun, 0) do
    prefix = ReviewRelay.Tenancy.prefix(tenant_id)

    if Repo.in_transaction?() and Process.get(:reviewrelay_insights_prefix) == prefix do
      fun.()
    else
      {:ok, result} =
        Repo.transaction(
          fn ->
            %{rows: [[previous]]} = Repo.query!("SELECT current_setting('search_path')", [])
            previous_prefix = Process.put(:reviewrelay_insights_prefix, prefix)
            Repo.query!("SELECT set_config('search_path', $1, true)", [prefix <> ", public"])

            # On an exception the transaction (or sandbox savepoint) rolls back, which also undoes SET LOCAL.
            try do
              result = fun.()
              Repo.query!("SELECT set_config('search_path', $1, true)", [previous])
              result
            after
              restore_prefix(previous_prefix)
            end
          end,
          timeout: :timer.minutes(10)
        )

      result
    end
  end

  defp restore_prefix(nil), do: Process.delete(:reviewrelay_insights_prefix)
  defp restore_prefix(prefix), do: Process.put(:reviewrelay_insights_prefix, prefix)

  @doc "Rows of a query result as string-keyed maps."
  def rows(%{columns: columns, rows: rows}) when is_list(columns) do
    Enum.map(rows, fn row -> columns |> Enum.zip(Enum.map(row, &normalize/1)) |> Map.new() end)
  end

  def rows(_), do: []

  @doc "First row (or nil)."
  def one(result), do: result |> rows() |> List.first()

  @doc "First column of the first row (or nil)."
  def scalar(%{rows: [[value | _] | _]}), do: normalize(value)
  def scalar(_), do: nil

  @doc "First column of every row."
  def column(%{rows: rows}), do: Enum.map(rows, fn [value | _] -> normalize(value) end)

  @doc "Number of affected rows."
  def affected(%{num_rows: n}), do: n || 0

  defp normalize(%Decimal{} = d) do
    if Decimal.integer?(d), do: Decimal.to_integer(d), else: Decimal.to_float(d)
  end

  defp normalize(value), do: value

  # ------------------------------------------------------------------ values

  @doc "Number or 0 (like `Number(x || 0)`)."
  def num(nil), do: 0
  def num(n) when is_number(n), do: n
  def num(%Decimal{} = d), do: Decimal.to_float(d)
  def num(true), do: 1
  def num(false), do: 0

  def num(s) when is_binary(s) do
    case Float.parse(s) do
      {f, _} -> if f == trunc(f), do: trunc(f), else: f
      :error -> 0
    end
  end

  def num(_), do: 0

  @doc "JavaScript `Math.round` (half rounds towards +infinity)."
  def js_round(n) when is_number(n), do: trunc(Float.floor(n + 0.5))

  def clamp(n, min \\ 0, max \\ 100), do: n |> Kernel.max(min) |> Kernel.min(max)

  def avg([]), do: 0
  def avg(values), do: Enum.sum(values) / length(values)

  def ratio(_n, d) when d in [0, nil], do: 0
  def ratio(n, d), do: n / d

  # ------------------------------------------------------------------ time

  @day_ms 86_400_000

  def day_ms, do: @day_ms

  @doc "Current time as a naive UTC timestamp (the column type of every `*_at`)."
  def now, do: NaiveDateTime.utc_now()

  @doc "Now minus `ms` milliseconds."
  def ago(ms), do: NaiveDateTime.add(now(), -trunc(ms), :millisecond)

  def days_ago(days), do: ago(days * @day_ms)

  @doc "`Date#toISOString()` (millisecond precision, `Z`)."
  def js_iso(nil), do: nil

  def js_iso(%NaiveDateTime{} = n), do: n |> DateTime.from_naive!("Etc/UTC") |> js_iso()

  def js_iso(%DateTime{} = dt) do
    dt = DateTime.shift_zone!(dt, "Etc/UTC")
    {us, _} = dt.microsecond
    DateTime.to_iso8601(%{dt | microsecond: {div(us, 1000) * 1000, 3}})
  end

  def js_iso(value) when is_binary(value), do: value

  @doc "`toISOString().slice(0, 10)`."
  def day_key(%NaiveDateTime{} = n), do: n |> NaiveDateTime.to_date() |> Date.to_iso8601()

  @doc "Milliseconds since the epoch."
  def ms(nil), do: nil
  def ms(%NaiveDateTime{} = n), do: n |> DateTime.from_naive!("Etc/UTC") |> DateTime.to_unix(:millisecond)
  def ms(%DateTime{} = dt), do: DateTime.to_unix(dt, :millisecond)

  def ms(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, dt, _} -> DateTime.to_unix(dt, :millisecond)
      _ -> naive_ms(value)
    end
  end

  defp naive_ms(value) do
    case NaiveDateTime.from_iso8601(value) do
      {:ok, n} -> ms(n)
      _ -> nil
    end
  end

  @doc "Parses an ISO date/datetime (with or without zone) into a naive UTC timestamp."
  def parse_time(nil), do: nil
  def parse_time(""), do: nil
  def parse_time(%NaiveDateTime{} = n), do: n
  def parse_time(%DateTime{} = dt), do: dt |> DateTime.shift_zone!("Etc/UTC") |> DateTime.to_naive()

  def parse_time(value) when is_binary(value) do
    value = String.trim(value)

    case DateTime.from_iso8601(value) do
      {:ok, dt, _} -> parse_time(dt)
      _ -> parse_naive(value)
    end
  end

  def parse_time(_), do: nil

  defp parse_naive(value) do
    with {:error, _} <- NaiveDateTime.from_iso8601(value),
         {:error, _} <- NaiveDateTime.from_iso8601(value <> ":00"),
         {:ok, date} <- Date.from_iso8601(value) do
      NaiveDateTime.new!(date, ~T[00:00:00])
    else
      {:ok, %NaiveDateTime{} = n} -> n
      _ -> nil
    end
  end

  # ------------------------------------------------------------------ json

  @doc "`JSON.stringify` of a term; timestamps become ISO strings."
  def encode(value), do: value |> json_safe() |> Jason.encode!()

  @doc "`JSON.parse` with fallback."
  def decode(raw, fallback \\ %{})
  def decode(nil, fallback), do: fallback
  def decode("", fallback), do: fallback

  def decode(raw, fallback) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, value} -> value
      _ -> fallback
    end
  end

  def decode(_raw, fallback), do: fallback

  @doc "Converts timestamps to ISO strings and tuples to lists so the value is JSON-encodable."
  def json_safe(%NaiveDateTime{} = n), do: js_iso(n)
  def json_safe(%DateTime{} = dt), do: js_iso(dt)
  def json_safe(%Date{} = d), do: Date.to_iso8601(d)
  def json_safe(%Decimal{} = d), do: normalize(d)
  def json_safe(%{__struct__: _} = struct), do: struct |> Map.from_struct() |> json_safe()
  def json_safe(map) when is_map(map), do: Map.new(map, fn {k, v} -> {k, json_safe(v)} end)
  def json_safe(list) when is_list(list), do: Enum.map(list, &json_safe/1)
  def json_safe(tuple) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> json_safe()
  def json_safe(value), do: value

  @doc "Counts values in first-appearance order: `[{value, count}]`."
  def count_ordered(values) do
    {order, counts} =
      Enum.reduce(values, {[], %{}}, fn value, {order, counts} ->
        if Map.has_key?(counts, value),
          do: {order, Map.update!(counts, value, &(&1 + 1))},
          else: {[value | order], Map.put(counts, value, 1)}
      end)

    order |> Enum.reverse() |> Enum.map(&{&1, Map.fetch!(counts, &1)})
  end

  @doc "Stable descending sort by count of `[{key, count}]`."
  def sort_counts_desc(pairs), do: Enum.sort_by(pairs, fn {_, count} -> -count end)
end
