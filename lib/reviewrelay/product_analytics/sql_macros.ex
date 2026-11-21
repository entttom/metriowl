defmodule ReviewRelay.ProductAnalytics.SQLMacros do
  @moduledoc """
  The SQL helpers of the read model. Statements are always literals at the call site (module attributes and string
  literals joined at compile time, never input); every value goes in as a `$n` parameter.

  The common event filter (`event_filter/0`) expects the parameters `$1` app ids (`text[]` or NULL = all apps of the
  tenant), `$2`/`$3` first/last UTC day, `$4` platform, `$5` app version, `$6` OS name (each NULL = any), `$7` include
  debug events (boolean).
  """

  @event_filter """
  ($1::text[] IS NULL OR e.app_id = ANY($1::text[])) AND e.day BETWEEN $2::date AND $3::date
  AND ($4::text IS NULL OR e.platform = $4::text) AND ($5::text IS NULL OR e.app_version = $5::text)
  AND ($6::text IS NULL OR e.os_name = $6::text) AND ($7::boolean OR NOT e.is_debug)
  """

  @doc false
  def event_filter, do: @event_filter

  @doc "Runs a literal statement and returns rows as string-keyed maps."
  defmacro sql(statement, params) do
    quote do
      unquote(statement)
      |> then(&ReviewRelay.Repo.query!(&1, unquote(params), timeout: :timer.seconds(60)))
      |> ReviewRelay.Insights.SQL.rows()
    end
  end

  @doc "The seven parameters of `event_filter/0`."
  def filter_params(scope, filters, from, to),
    do: [scope, from, to, filters.platform, filters.version, filters.os, filters.debug]
end
