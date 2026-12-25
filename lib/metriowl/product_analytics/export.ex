defmodule MetriOwl.ProductAnalytics.Export do
  @moduledoc """
  CSV export of the dashboard figures (`GET /api/usage/export?kind=…&<filters>`). Kinds: `daily`, `events`,
  `versions`, `builds`, `os`, `countries`, `errors` (error groups, at most 100), `features`, `retention`. Every export is built from the same access-checked reads as the pages;
  it contains aggregated figures only (never installation or session ids). `versions`, `builds` and `retention` need
  an app when the data of several apps would be mixed, `features` always does (`:app_required`). Header row in English (stable column
  names for tools), empty cell = not available. Cells are encoded by `CSV.encode_row/1` (quoting,
  formula-injection protection).
  """

  import MetriOwl.ProductAnalytics.SQLMacros

  alias MetriOwl.ProductAnalytics.{Events, Features, Metrics, Query, RetentionAnalysis}
  alias MetriOwl.Sales.Export, as: CSV

  @ef MetriOwl.ProductAnalytics.SQLMacros.event_filter()

  @kinds ~w(daily events versions builds os countries errors features retention)

  # Meaningless across apps: equal version numbers of different apps would fall into one row.
  @per_app ~w(versions builds retention)

  def kinds, do: @kinds

  @doc "`{:ok, [row], filename}` or `{:error, :unknown_kind | :no_access | :app_required}`."
  def rows(actor, kind, filters) when kind in @kinds do
    with false <- kind in @per_app and Metrics.mixed?(filters, Metrics.apps(actor)),
         [_ | _] = rows <- build(actor, kind, filters) do
      {:ok, rows, "usage-#{kind}-#{filters.from}-#{filters.to}.csv"}
    else
      true -> {:error, :app_required}
      {:error, _} = error -> error
    end
  end

  def rows(_actor, _kind, _filters), do: {:error, :unknown_kind}

  @doc "CSV iodata of rows."
  def encode(rows), do: Enum.map(rows, &CSV.encode_row/1)

  defp build(actor, "daily", filters) do
    case Metrics.overview(actor, filters) do
      nil ->
        {:error, :no_access}

      _ ->
        [
          ~w(date users active_installations new_installations returning_installations sessions events source)
          | Enum.map(
              Metrics.daily(actor, filters),
              &[
                &1.date,
                &1.users,
                &1.active_installations,
                &1.new_installations,
                &1.returning_installations,
                &1.sessions,
                &1.events,
                &1.source
              ]
            )
        ]
    end
  end

  defp build(actor, "countries", filters) do
    if Metrics.overview(actor, filters) do
      [
        ~w(country active_installations share sessions events)
        | Enum.map(
            Metrics.breakdown(actor, filters, :country_code),
            &[&1.value, &1.active_installations, &1.share, &1.sessions, &1.events]
          )
      ]
    else
      {:error, :no_access}
    end
  end

  defp build(actor, "errors", filters) do
    case MetriOwl.ProductAnalytics.Errors.groups(actor, filters, limit: 100) do
      nil ->
        {:error, :no_access}

      %{groups: groups} ->
        [
          ~w(app_id error_type message severity kind reports sessions users first_seen last_seen versions fingerprint)
          | Enum.map(
              groups,
              &[
                &1.app_id,
                &1.error_type,
                &1.message,
                &1.severity,
                &1.kind,
                &1.count,
                &1.sessions,
                &1.users,
                iso(&1.first_seen),
                iso(&1.last_seen),
                Enum.join(&1.versions, " "),
                &1.fingerprint
              ]
            )
        ]
    end
  end

  defp build(actor, "events", filters) do
    if Metrics.overview(actor, filters) do
      [
        ~w(event events previous_events change sessions installations)
        | Enum.map(
            Events.top(actor, filters, limit: 500),
            &[&1.name, &1.events, &1.previous_events, &1.change, &1.sessions, &1.installations]
          )
      ]
    else
      {:error, :no_access}
    end
  end

  defp build(actor, kind, filters) when kind in ["versions", "builds", "os"] do
    dimension = %{"versions" => :app_version, "builds" => :app_build, "os" => :os_version}[kind]

    if Metrics.overview(actor, filters) do
      [
        [Atom.to_string(dimension), "active_installations", "share", "sessions", "events"]
        | Enum.map(
            Metrics.breakdown(actor, filters, dimension),
            &[&1.value, &1.active_installations, &1.share, &1.sessions, &1.events]
          )
      ]
    else
      {:error, :no_access}
    end
  end

  defp build(_actor, "features", %{app_id: nil}), do: {:error, :app_required}

  defp build(actor, "features", filters) do
    case Features.adoption(actor, filters) do
      nil ->
        {:error, :no_access}

      adoption ->
        [
          ~w(feature key enabled reporting share_reporting active_enabled share_active stale usage_events usage_installations)
          | Enum.map(adoption.features, fn f ->
              [
                f.label,
                f.key,
                f.enabled,
                f.reporting,
                f.share_reporting,
                f.active_enabled,
                f.share_active,
                f.stale,
                if(f.usage_events == [], do: nil, else: f.usage_count),
                if(f.usage_events == [], do: nil, else: f.usage_installations)
              ]
            end)
        ]
    end
  end

  defp build(actor, "retention", filters) do
    case RetentionAnalysis.cohorts(actor, filters) do
      nil ->
        {:error, :no_access}

      %{cohorts: cohorts} ->
        [
          ~w(cohort_day installations d1 d7 d30 returned source)
          | Enum.map(cohorts, &[&1.day, &1.size, &1.d1, &1.d7, &1.d30, &1.returned, &1.source])
        ]
    end
  end

  # ------------------------------------------------------------------------------------------------ raw events

  @raw_columns ~w(event_at received_at app_id event_name platform app_version app_build os_name os_version device_model
    locale sdk_version is_debug session_id installation_id props)
  @raw_chunk 5000
  @raw_max 5_000_000

  @doc """
  Raw events of the filtered range (admins only; like Aptabase's raw export) as a lazy stream of encoded lines:
  `format` `"csv"` (header + one row per event, `props` as JSON text) or `"json"` (JSON Lines, one object per event).
  Contains session and installation ids – the caller audits the export. Read in chunks of 5000 rows by id (keyset),
  at most 5 000 000 rows. `{:ok, stream, filename}` or `{:error, :forbidden | :no_access | :unknown_format}`.
  """
  def raw_stream(actor, filters, format) when format in ["csv", "json"] do
    with :ok <- admin(actor),
         %{} = ctx <- Query.ctx(actor) || {:error, :no_access},
         scope when scope != :none <- Query.scope(ctx, filters.app_id) do
      head = if format == "csv", do: [CSV.encode_row(@raw_columns)], else: []

      body =
        Stream.resource(
          fn -> {0, 0} end,
          fn
            :done ->
              {:halt, :done}

            {last_id, total} when total >= @raw_max ->
              {:halt, {last_id, total}}

            {last_id, total} ->
              rows = raw_chunk(ctx, scope, filters, last_id)

              case rows do
                [] -> {:halt, :done}
                rows -> {Enum.map(rows, &encode_raw(&1, format)), {List.last(rows)["id"], total + length(rows)}}
              end
          end,
          fn _ -> :ok end
        )

      {:ok, Stream.concat(head, body),
       "usage-raw-#{filters.from}-#{filters.to}.#{if format == "csv", do: "csv", else: "jsonl"}"}
    else
      :none -> {:error, :no_access}
      {:error, _} = error -> error
    end
  end

  def raw_stream(_actor, _filters, _format), do: {:error, :unknown_format}

  defp admin(actor) do
    if MetriOwl.Actor.admin?(actor), do: :ok, else: {:error, :forbidden}
  end

  defp raw_chunk(ctx, scope, filters, last_id) do
    Query.run(ctx, fn ->
      sql(
        """
        SELECT e.id, e.event_at, e.received_at, e.app_id, e.event_name, e.platform, e.app_version, e.app_build,
               e.os_name, e.os_version, e.device_model, e.locale, e.sdk_version, e.is_debug, e.session_id,
               e.installation_id, e.props
        FROM pa_events e
        WHERE e.id > $8 AND
        """ <> @ef <> " ORDER BY e.id LIMIT $9",
        filter_params(scope, filters, filters.from, filters.to) ++ [last_id, @raw_chunk]
      )
    end)
  end

  defp encode_raw(row, "csv") do
    @raw_columns
    |> Enum.map(fn
      "props" -> Jason.encode!(row["props"] || %{})
      col -> iso(row[col])
    end)
    |> CSV.encode_row()
  end

  defp encode_raw(row, "json"), do: [Jason.encode!(Map.take(row, @raw_columns)), "\n"]

  # Timestamps as ISO 8601 in CSV cells (the shared CSV encoder would print Elixir terms).
  defp iso(%NaiveDateTime{} = at), do: NaiveDateTime.to_iso8601(at)
  defp iso(%DateTime{} = at), do: DateTime.to_iso8601(at)
  defp iso(value), do: value
end
