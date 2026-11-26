defmodule MetriOwl.ProductAnalytics.Rejections do
  @moduledoc """
  Counts what the ingestion endpoints reject, so admins see why events of an app key do not arrive (Settings →
  Product analytics → App keys, last 7 days). Nothing is counted per request in the database: counters live in an
  ETS table and are written once a minute to `pa_rejections_daily` (per UTC day, key and reason), plus one log line
  with the totals. No IP address, User-Agent or payload is kept.

  Reasons: `rate_limited` (per-IP/per-key limit, reported by `MetriOwlWeb.Plugs.MachineRateLimit` via telemetry),
  `payload_too_large`, `invalid_json`, `invalid_event` (per event), `quota_exceeded`, `key_disabled`,
  `session_limit` (per event), `debug_not_stored` (per event), `error_quota_exceeded`, `error_reports_invalid`.

  Rejections before the key is known (rate limit, body size) are recorded by the key's digest and attributed during
  the flush through `pa_key_directory`; unknown keys are dropped. At most 500 distinct keys are tracked per minute.
  """
  use GenServer

  require Logger

  alias MetriOwl.Insights.SQL
  alias MetriOwl.Repo

  @table :pa_rejections
  @flush_ms :timer.minutes(1)
  @max_sources 500

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Counts `n` rejections of a resolved key (`%{tenant_id, key: %{id}}`)."
  def record(%{tenant_id: tenant_id, key: %{id: key_id}}, reason, n \\ 1) when n > 0,
    do: bump({:key, tenant_id, key_id}, reason, n)

  @doc "Counts a rejection for which only the raw `App-Key` header is known."
  def record_raw(raw_key, reason) when is_binary(raw_key) and raw_key != "" do
    bump({:digest, MetriOwl.ProductAnalytics.Keys.digest(raw_key)}, reason, 1)
  end

  def record_raw(_raw_key, _reason), do: :ok

  defp bump(source, reason, n) do
    key = {source, reason, Date.utc_today()}

    cond do
      :ets.whereis(@table) == :undefined ->
        :ok

      :ets.member(@table, key) or :ets.info(@table, :size) < @max_sources ->
        :ets.update_counter(@table, key, n, {key, 0})
        :ok

      true ->
        :ok
    end
  rescue
    ArgumentError -> :ok
  end

  @doc "Writes the counters to the database now (tests, shutdown)."
  def flush, do: GenServer.call(__MODULE__, :flush)

  @doc """
  Rejections of the last `days` days per key and reason, for admins: `[%{key_id, reason, count}]`. System read in
  the tenant schema; the caller checks the role.
  """
  def summary(tenant_id, days \\ 7) do
    since = Date.add(Date.utc_today(), 1 - days)

    SQL.run(tenant_id, fn ->
      Repo.query!(
        """
        SELECT key_id, reason, SUM(count)::bigint AS count FROM pa_rejections_daily
        WHERE day >= $1::date GROUP BY 1, 2 ORDER BY 3 DESC
        """,
        [since]
      )
      |> SQL.rows()
      |> Enum.map(&%{key_id: &1["key_id"], reason: &1["reason"], count: &1["count"]})
    end)
  end

  @impl true
  def init(_opts) do
    :ets.new(@table, [:named_table, :public, :set, write_concurrency: true])

    :telemetry.attach(
      "pa-rejections-rate-limit",
      [:metriowl, :machine_rate_limit, :rejected],
      &__MODULE__.handle_rate_limit/4,
      nil
    )

    Process.flag(:trap_exit, true)
    schedule()
    {:ok, %{}}
  end

  @doc false
  def handle_rate_limit(_event, _measurements, %{path: "/api/v0/" <> _, app_key: key}, _config),
    do: record_raw(key, "rate_limited")

  def handle_rate_limit(_event, _measurements, _metadata, _config), do: :ok

  @impl true
  def handle_info(:flush, state) do
    do_flush()
    schedule()
    {:noreply, state}
  end

  @impl true
  def handle_call(:flush, _from, state) do
    do_flush()
    {:reply, :ok, state}
  end

  @impl true
  def terminate(_reason, _state), do: do_flush()

  defp schedule, do: Process.send_after(self(), :flush, @flush_ms)

  defp do_flush do
    entries = take_all()

    if entries != [] do
      entries
      |> Enum.flat_map(fn entry ->
        try do
          Enum.map(attribute(entry), fn {tenant_id, row} -> {tenant_id, row, entry} end)
        rescue
          _ ->
            restore([entry])
            []
        end
      end)
      |> Enum.group_by(&elem(&1, 0))
      |> Enum.each(fn {tenant_id, items} ->
        if write(tenant_id, Enum.map(items, &elem(&1, 1))) == :error, do: restore(Enum.map(items, &elem(&1, 2)))
      end)

      total = entries |> Enum.map(&elem(&1, 1)) |> Enum.sum()

      by_reason =
        entries
        |> Enum.group_by(fn {{_source, reason, _day}, _n} -> reason end, &elem(&1, 1))
        |> Enum.map_join(", ", fn {reason, counts} -> "#{reason}=#{Enum.sum(counts)}" end)

      Logger.info("[product_analytics] rejected in the last minute: #{total} (#{by_reason})")
    end

    :ok
  end

  # Each counter is taken atomically, so increments that arrive during the flush stay for the next one.
  defp take_all do
    @table
    |> :ets.select([{{:"$1", :_}, [], [:"$1"]}])
    |> Enum.flat_map(&:ets.take(@table, &1))
  end

  # Counts that could not be written go back into the table (retried with the next flush).
  # Counters older than yesterday are dropped (e.g. a deleted workspace), so failures cannot pile up.
  defp restore(entries) do
    oldest = Date.add(Date.utc_today(), -1)

    for {{_source, _reason, day} = key, n} <- entries, Date.compare(day, oldest) != :lt do
      :ets.update_counter(@table, key, n, {key, 0})
    end

    :ok
  end

  defp attribute({{{:key, tenant_id, key_id}, reason, day}, n}), do: [{tenant_id, {day, key_id, reason, n}}]

  defp attribute({{{:digest, digest}, reason, day}, n}) do
    case Repo.query!("SELECT tenant_id, key_id FROM pa_key_directory WHERE key_hash = $1", [digest]) do
      %{rows: [[tenant_id, key_id]]} -> [{tenant_id, {day, key_id, reason, n}}]
      _ -> []
    end
  end

  defp write(tenant_id, rows) do
    # The same key can appear by id and by digest: one row per (day, key, reason) for ON CONFLICT.
    rows =
      rows
      |> Enum.group_by(fn {day, key_id, reason, _n} -> {day, key_id, reason} end, &elem(&1, 3))
      |> Enum.map(fn {{day, key_id, reason}, counts} -> {day, key_id, reason, Enum.sum(counts)} end)

    SQL.run(tenant_id, fn ->
      Repo.query!(
        """
        INSERT INTO pa_rejections_daily (day, key_id, reason, count)
        SELECT * FROM unnest($1::date[], $2::text[], $3::text[], $4::bigint[])
        ON CONFLICT (day, key_id, reason) DO UPDATE SET count = pa_rejections_daily.count + EXCLUDED.count
        """,
        [
          Enum.map(rows, &elem(&1, 0)),
          Enum.map(rows, &elem(&1, 1)),
          Enum.map(rows, &elem(&1, 2)),
          Enum.map(rows, &elem(&1, 3))
        ]
      )
    end)

    :ok
  rescue
    _ -> :error
  end
end
