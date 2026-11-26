defmodule MetriOwl.ProductAnalytics.Errors do
  @moduledoc """
  Error reports (`pa_errors`) for the dashboard tab *Errors*, REST (`/api/v1/usage/errors*`) and MCP
  (`usage_errors`). Same app permissions as every read (`MetriOwl.ProductAnalytics.Query`).

  * `groups/3` – reports grouped by fingerprint (type + first stack frames): count, affected sessions and users
    (daily user hash of the session), first/last seen, versions, newest message; ordered by count.
  * `list/3` – single reports, newest first, with paging (`offset`, `limit` ≤ 100) and the total.
  * `types/2`, `daily/2` – error types of the range and reports per UTC day.
  * `get/3`, `for_session/4` – one report with stack trace, the reports of one session.

  Filters: the common ones (`app`, range, `platform`, `version`, `os`, `debug`, `country`) plus the options
  `error_type`, `severity`, `kind` and `fingerprint`.
  """

  import MetriOwl.ProductAnalytics.SQLMacros

  alias MetriOwl.ProductAnalytics.Query

  @filter """
  ($1::text[] IS NULL OR x.app_id = ANY($1::text[])) AND x.day BETWEEN $2::date AND $3::date
  AND ($4::text IS NULL OR x.platform = $4::text) AND ($5::text IS NULL OR x.app_version = $5::text)
  AND ($6::text IS NULL OR x.os_name = $6::text)
  AND (($7::jsonb->>'debug') = 'include' OR x.is_debug = (($7::jsonb->>'debug') = 'only'))
  AND ($7::jsonb->>'from_at' IS NULL OR x.occurred_at >= ($7::jsonb->>'from_at')::timestamp)
  AND ($7::jsonb->>'country' IS NULL OR x.country_code = $7::jsonb->>'country')
  AND ($8::text IS NULL OR x.error_type = $8::text) AND ($9::text IS NULL OR x.severity = $9::text)
  AND ($10::text IS NULL OR x.kind = $10::text) AND ($11::text IS NULL OR x.fingerprint = $11::text)
  """

  @columns """
  x.id, x.app_id, x.occurred_at, x.received_at, x.error_type, x.message, x.fingerprint, x.severity, x.kind,
  x.platform, x.os_name, x.os_version, x.app_version, x.app_build, x.sdk_version, x.session_id, x.country_code,
  x.is_debug
  """

  @doc "Allowed values of the `severity` and `kind` options."
  def severities, do: ~w(fatal error)
  def kinds, do: ~w(crash unhandled taskException handled)

  @doc "Error groups of the range: `%{groups: [...], total: n}` (nil without access)."
  def groups(actor, filters, opts \\ []) do
    with_scope(actor, filters, opts, fn scope, ctx ->
      params = params(scope, filters, opts)
      {limit, offset} = page(opts)

      Query.run(ctx, fn ->
        rows =
          sql(
            """
            SELECT x.app_id, x.fingerprint, COUNT(*)::bigint AS n,
                   COUNT(DISTINCT NULLIF(x.session_id, ''))::bigint AS sessions,
                   COUNT(DISTINCT s.user_hash)::bigint AS users,
                   MIN(x.occurred_at) AS first_seen, MAX(x.occurred_at) AS last_seen,
                   (array_agg(x.error_type ORDER BY x.occurred_at DESC))[1] AS error_type,
                   (array_agg(x.message ORDER BY x.occurred_at DESC))[1] AS message,
                   (array_agg(x.severity ORDER BY x.occurred_at DESC))[1] AS severity,
                   (array_agg(x.kind ORDER BY x.occurred_at DESC))[1] AS kind,
                   (array_agg(x.id ORDER BY x.occurred_at DESC))[1] AS latest_id,
                   array_agg(DISTINCT x.app_version) AS versions
            FROM pa_errors x
            LEFT JOIN pa_sessions s ON s.app_id = x.app_id AND s.session_id = x.session_id
            WHERE
            """ <> @filter <> " GROUP BY 1, 2 ORDER BY 3 DESC, 7 DESC LIMIT $12 OFFSET $13",
            params ++ [limit, offset]
          )

        [total] =
          sql(
            "SELECT COUNT(DISTINCT (x.app_id, x.fingerprint))::bigint AS n FROM pa_errors x WHERE " <> @filter,
            params
          )

        %{groups: Enum.map(rows, &group/1), total: total["n"], limit: limit, offset: offset}
      end)
    end)
  end

  @doc "Single reports of the range, newest first: `%{errors: [...], total: n}` (nil without access)."
  def list(actor, filters, opts \\ []) do
    with_scope(actor, filters, opts, fn scope, ctx ->
      params = params(scope, filters, opts)
      {limit, offset} = page(opts)

      Query.run(ctx, fn ->
        rows =
          sql(
            "SELECT " <>
              @columns <>
              " FROM pa_errors x WHERE " <> @filter <> " ORDER BY x.occurred_at DESC, x.id LIMIT $12 OFFSET $13",
            params ++ [limit, offset]
          )

        [total] = sql("SELECT COUNT(*)::bigint AS n FROM pa_errors x WHERE " <> @filter, params)
        %{errors: Enum.map(rows, &report/1), total: total["n"], limit: limit, offset: offset}
      end)
    end)
  end

  @doc "Error types of the range with their counts: `[%{error_type, count}]`."
  def types(actor, filters, opts \\ []) do
    with_scope(actor, filters, opts, fn scope, ctx ->
      Query.run(ctx, fn ->
        sql(
          "SELECT x.error_type, COUNT(*)::bigint AS n FROM pa_errors x WHERE " <>
            @filter <> " GROUP BY 1 ORDER BY 2 DESC LIMIT 100",
          params(scope, filters, Keyword.delete(opts, :error_type))
        )
        |> Enum.map(&%{error_type: &1["error_type"], count: &1["n"]})
      end)
    end) || []
  end

  @doc "Reports and distinct errors per UTC day of the range: `[%{date, errors, groups}]`."
  def daily(actor, filters, opts \\ []) do
    with_scope(actor, filters, opts, fn scope, ctx ->
      by_day =
        Query.run(ctx, fn ->
          sql(
            "SELECT x.day, COUNT(*)::bigint AS n, COUNT(DISTINCT x.fingerprint)::bigint AS g FROM pa_errors x WHERE " <>
              @filter <> " GROUP BY 1",
            params(scope, filters, opts)
          )
        end)
        |> Map.new(&{&1["day"], &1})

      Enum.map(Date.range(filters.from, filters.to), fn day ->
        row = Map.get(by_day, day, %{})
        %{date: day, errors: row["n"] || 0, groups: row["g"] || 0}
      end)
    end) || []
  end

  @doc "One report with its stack trace, or nil."
  def get(actor, app_id, id) when is_binary(app_id) and is_binary(id) do
    with %{} = ctx <- Query.ctx(actor),
         [_] = scope <- Query.scope(ctx, app_id) do
      Query.run(ctx, fn ->
        case sql(
               "SELECT " <>
                 @columns <> ", x.stack_trace FROM pa_errors x WHERE x.app_id = ANY($1::text[]) AND x.id = $2",
               [scope, id]
             ) do
          [row] -> row |> report() |> Map.put(:stack_trace, row["stack_trace"])
          _ -> nil
        end
      end)
    else
      _ -> nil
    end
  end

  def get(_actor, _app_id, _id), do: nil

  @doc "Reports of one session (oldest first, at most 100)."
  def for_session(actor, app_id, session_id) when is_binary(app_id) and is_binary(session_id) do
    with %{} = ctx <- Query.ctx(actor),
         [_] = scope <- Query.scope(ctx, app_id) do
      Query.run(ctx, fn ->
        sql(
          "SELECT " <>
            @columns <>
            " FROM pa_errors x WHERE x.app_id = ANY($1::text[]) AND x.session_id = $2 ORDER BY x.occurred_at LIMIT 100",
          [scope, session_id]
        )
        |> Enum.map(&report/1)
      end)
    else
      _ -> []
    end
  end

  def for_session(_actor, _app_id, _session_id), do: []

  # ------------------------------------------------------------------------------------------------ helpers

  defp with_scope(actor, filters, opts, fun) do
    with %{} = ctx <- Query.ctx(actor, opts),
         scope when scope != :none <- Query.scope(ctx, filters.app_id) do
      fun.(scope, ctx)
    else
      _ -> nil
    end
  end

  defp params(scope, filters, opts) do
    filter_params(scope, filters, filters.from, filters.to) ++
      [
        opt(opts, :error_type, 100),
        if(opts[:severity] in severities(), do: opts[:severity]),
        if(opts[:kind] in kinds(), do: opts[:kind]),
        opt(opts, :fingerprint, 64)
      ]
  end

  defp opt(opts, key, max) do
    case opts[key] do
      value when is_binary(value) and value != "" ->
        if String.valid?(value) and not String.contains?(value, <<0>>), do: String.slice(value, 0, max)

      _ ->
        nil
    end
  end

  defp page(opts) do
    limit = opts |> Keyword.get(:limit, 50) |> int(50) |> max(1) |> min(100)
    offset = opts |> Keyword.get(:offset, 0) |> int(0) |> max(0) |> min(100_000)
    {limit, offset}
  end

  defp int(n, _default) when is_integer(n), do: n

  defp int(n, default) when is_binary(n) do
    case Integer.parse(n) do
      {i, ""} -> i
      _ -> default
    end
  end

  defp int(_n, default), do: default

  defp group(r) do
    %{
      app_id: r["app_id"],
      fingerprint: r["fingerprint"],
      count: r["n"],
      sessions: r["sessions"],
      users: r["users"],
      first_seen: r["first_seen"],
      last_seen: r["last_seen"],
      error_type: r["error_type"],
      message: r["message"],
      severity: r["severity"],
      kind: r["kind"],
      latest_id: r["latest_id"],
      versions: r["versions"] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.sort(:desc)
    }
  end

  defp report(r) do
    %{
      id: r["id"],
      app_id: r["app_id"],
      occurred_at: r["occurred_at"],
      received_at: r["received_at"],
      error_type: r["error_type"],
      message: r["message"],
      fingerprint: r["fingerprint"],
      severity: r["severity"],
      kind: r["kind"],
      platform: r["platform"],
      os_name: r["os_name"],
      os_version: r["os_version"],
      app_version: r["app_version"],
      app_build: r["app_build"],
      sdk_version: r["sdk_version"],
      session_id: r["session_id"],
      country_code: r["country_code"],
      is_debug: r["is_debug"]
    }
  end
end
