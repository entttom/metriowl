defmodule MetriOwl.ProductAnalytics.Signals do
  @moduledoc """
  Interface of the product analytics area for other areas (signatures stay stable). Every function takes the actor
  and applies the same app permissions as the dashboard; nothing here exposes installation ids (the one exception is
  `installation_context/4`, which is given an installation id and answers for exactly that installation).

  * `app_summary/3` – usage figures of one app for app overviews (`/usage/apps/:id`, MCP, REST).
  * `release_usage/4` – usage before and after the first appearance of an app version (release analysis).
  * `installation_context/4` – diagnostic snapshot of one installation for the support area (system work: takes the
    tenant id instead of an actor; the caller has already checked the app key and the installation secret).
  * `daily_active/5` – active installations per app and day (earnings per active user in the sales charts).
  * `feature_request_usage/3` – observed usage of the features linked to a feature request. The numbers describe
    what happened in the app; they do not prove that a request was the *reason* for any change (correlation, not
    causation) – callers must word them that way.
  """

  alias MetriOwl.Actor
  alias MetriOwl.Insights.SQL
  alias MetriOwl.ProductAnalytics.{Config, Feature, Features, Filters, Metrics, Query, Retention}

  import MetriOwl.ProductAnalytics.SQLMacros

  @doc """
  `%{has_data, active_installations: %{d1, d7, d30, d90}, sessions_30d, events_30d, new_installations_30d,
  coverage, features: [%{key, label, share_reporting, enabled, reporting}]}` or nil for an inaccessible app.
  """
  def app_summary(%Actor{} = actor, app_id, opts \\ []) when is_binary(app_id) do
    filters = Filters.parse(%{"app" => app_id, "range" => "30d"}, Keyword.get(opts, :today, Filters.today()))

    case Metrics.overview(actor, filters, opts) do
      nil ->
        nil

      overview ->
        adoption = Features.adoption(actor, filters, opts)

        %{
          has_data: overview.current.events > 0,
          active_installations: overview.windows,
          sessions_30d: overview.current.sessions,
          events_30d: overview.current.events,
          new_installations_30d: overview.current.new_installations,
          coverage: overview.current.coverage,
          features:
            Enum.map(
              (adoption && adoption.features) || [],
              &Map.take(&1, [:key, :label, :share_reporting, :enabled, :reporting])
            )
        }
    end
  end

  @doc """
  Active installations per app and UTC day, `%{{app_id, date} => count}`, of the accessible apps among `app_ids`
  (`nil` = every accessible app). Days without analytics data are missing (never `0`); debug events never count.
  """
  @spec daily_active(Actor.t(), [String.t()] | nil, Date.t(), Date.t(), keyword()) :: %{
          {String.t(), Date.t()} => non_neg_integer()
        }
  def daily_active(actor, app_ids, from, to, opts \\ [])

  def daily_active(%Actor{} = actor, app_ids, %Date{} = from, %Date{} = to, opts) do
    with %{} = ctx <- Query.ctx(actor, opts),
         apps when apps != :none <- Query.scope(ctx, nil) do
      raw_from = Retention.raw_from(ctx.today, Config.get(ctx.tenant_id))
      base = Filters.parse(%{}, ctx.today)

      Query.run(ctx, fn ->
        known =
          sql("SELECT DISTINCT app_id FROM pa_daily_rollups UNION SELECT DISTINCT app_id FROM pa_events", [])
          |> Enum.map(& &1["app_id"])

        allowed = Enum.filter(known, &((is_nil(apps) or &1 in apps) and (is_nil(app_ids) or &1 in app_ids)))

        for app_id <- allowed,
            row <- Metrics.daily_rows([app_id], %{base | from: from, to: to}, raw_from),
            is_integer(row.active_installations) and row.active_installations > 0,
            into: %{} do
          {{app_id, row.date}, row.active_installations}
        end
      end)
    else
      _ -> %{}
    end
  end

  def daily_active(_actor, _app_ids, _from, _to, _opts), do: %{}

  @doc "App versions seen by analytics with their first UTC day, newest first (at most `limit`, default 5)."
  def versions(%Actor{} = actor, app_id, opts \\ []) when is_binary(app_id) do
    limit = opts |> Keyword.get(:limit, 5) |> max(1) |> min(50)

    with %{} = ctx <- Query.ctx(actor, opts),
         [_] = scope <- Query.scope(ctx, app_id) do
      Query.run(ctx, fn ->
        sql(
          """
          SELECT app_version AS version, MIN(day) AS first_seen FROM (
            SELECT app_version, day FROM pa_events WHERE app_id = ANY($1::text[]) AND NOT is_debug AND app_version <> ''
            UNION ALL
            SELECT app_version, day FROM pa_daily_rollups
            WHERE app_id = ANY($1::text[]) AND NOT is_debug AND app_version NOT IN ('', '*')
          ) v GROUP BY 1 ORDER BY 2 DESC LIMIT $2
          """,
          [scope, limit]
        )
        |> Enum.map(&%{version: &1["version"], first_seen: &1["first_seen"]})
      end)
    else
      _ -> []
    end
  end

  @doc """
  Usage around the first day a version was seen (`first_seen` = first UTC day with an event of that version):
  `%{version, first_seen, before: %{avg_daily_active, avg_daily_events, days}, after: …, adoption: share of active
  installations on the version on the last day of the after-window, new_events: event names first seen after the
  release}` or nil (no events of that version, or inaccessible app). `window_days` default 14.
  """
  def release_usage(%Actor{} = actor, app_id, version, opts \\ []) when is_binary(app_id) and is_binary(version) do
    window = opts |> Keyword.get(:window_days, 14) |> max(1) |> min(60)

    with %{} = ctx <- Query.ctx(actor, opts),
         [_] = scope <- Query.scope(ctx, app_id) do
      raw_from = Retention.raw_from(ctx.today, Config.get(ctx.tenant_id))

      Query.run(ctx, fn ->
        first =
          sql(
            """
            SELECT MIN(day) AS first FROM (
              SELECT MIN(day) AS day FROM pa_events WHERE app_id = ANY($1::text[]) AND app_version = $2 AND NOT is_debug
              UNION ALL
              SELECT MIN(day) FROM pa_daily_rollups WHERE app_id = ANY($1::text[]) AND app_version = $2 AND NOT is_debug
            ) d
            """,
            [scope, version]
          )
          |> hd()
          |> Map.get("first")

        if first, do: release_window(scope, version, first, window, ctx.today, raw_from)
      end)
    else
      _ -> nil
    end
  end

  defp release_window(scope, version, first, window, today, raw_from) do
    before = {Date.add(first, -window), Date.add(first, -1)}
    aft = {first, Enum.min([Date.add(first, window - 1), today], Date)}
    base = Filters.parse(%{}, today)

    daily = fn {from, to} ->
      Metrics.daily_rows(scope, %{base | from: from, to: to}, raw_from)
    end

    stats = fn rows ->
      days = length(rows)
      active = rows |> Enum.map(& &1.active_installations) |> Enum.reject(&is_nil/1)

      %{
        days: days,
        avg_daily_active: if(active != [], do: Enum.sum(active) / length(active)),
        avg_daily_events: if(days > 0, do: Enum.sum(Enum.map(rows, & &1.events)) / days)
      }
    end

    {_, after_to} = aft

    [share] =
      sql(
        """
        SELECT COUNT(DISTINCT installation_id COLLATE "C") FILTER (WHERE app_version = $2)::bigint AS on_version,
               COUNT(DISTINCT installation_id COLLATE "C")::bigint AS total
        FROM pa_events WHERE app_id = ANY($1::text[]) AND day = $3::date AND NOT is_debug
        """,
        [scope, version, after_to]
      )

    new_events =
      sql(
        """
        SELECT e.event_name, COUNT(*)::bigint AS events FROM pa_events e
        WHERE e.app_id = ANY($1::text[]) AND e.day BETWEEN $2::date AND $3::date AND NOT e.is_debug
          AND NOT EXISTS (SELECT 1 FROM pa_events p WHERE p.app_id = e.app_id AND p.event_name = e.event_name
                          AND p.day < $2::date)
          AND NOT EXISTS (SELECT 1 FROM pa_daily_event_rollups r WHERE r.app_id = e.app_id
                          AND r.event_name = e.event_name AND r.day < $2::date)
        GROUP BY 1 ORDER BY 2 DESC LIMIT 20
        """,
        [scope, first, after_to]
      )
      |> Enum.map(&%{name: &1["event_name"], events: &1["events"]})

    %{
      version: version,
      first_seen: first,
      ranges: %{before: before, after: aft},
      before: stats.(daily.(before)),
      after: stats.(daily.(aft)),
      adoption: if(share["total"] > 0, do: share["on_version"] / share["total"]),
      window_complete: Date.compare(Date.add(first, window - 1), today) == :lt,
      new_events: if(Date.compare(Date.add(first, -1), raw_from) != :lt, do: new_events, else: nil)
    }
  end

  @context_events 20
  @context_errors 5
  @context_message_chars 500
  @installation_id ~r/^[A-Za-z0-9_-]{8,64}$/

  @doc """
  Diagnostic snapshot of one installation for a support message (interface for `MetriOwl.Support`; system work, the
  caller has already verified the app key and the installation secret).

  `installation_id` is the id the app sends with its events; `session_id` the current session of the app (may be nil
  or unknown). Times are UTC `DateTime`s. Returns `nil` when the app has no usage data for that installation id; otherwise

      %{
        platform, app_version, app_build, first_version, os_name, os_version, is_debug, last_seen_at,
        device_model,            # of the session, "" when the session is unknown
        feature_state,           # %{"feature_key" => true | false}, last reported state
        feature_state_at,
        recent_events,           # [%{name, at}] newest first, names only (never properties), of this session
        recent_errors            # [%{id, error_type, message, severity, kind, app_version, occurred_at}] newest first,
                                 # of all sessions of this installation
      }

  A session that does not belong to the installation yields no events (session ids are scoped to the app, so a
  guessed id never exposes another installation's events); errors are always joined through the installation's own
  sessions. Messages are the cleaned texts of `pa_errors` cut to #{@context_message_chars} characters.
  Options: `:events` (default #{@context_events}) and `:errors` (default #{@context_errors}) limit the lists.
  """
  @spec installation_context(String.t(), String.t(), String.t(), String.t() | nil, keyword()) :: map() | nil
  def installation_context(tenant_id, app_id, installation_id, session_id, opts \\ [])
      when is_binary(tenant_id) and is_binary(app_id) do
    id = installation_id |> to_string() |> String.trim() |> String.downcase()
    session = session_id |> to_string() |> String.trim()
    events = opts |> Keyword.get(:events, @context_events) |> max(0) |> min(100)
    errors = opts |> Keyword.get(:errors, @context_errors) |> max(0) |> min(50)

    if Regex.match?(@installation_id, id) do
      SQL.run(tenant_id, fn -> installation_snapshot(app_id, id, session, events, errors) end)
    end
  end

  @doc """
  The facts of an installation that announcements are targeted by (`MetriOwl.Support.Targeting`):
  `%{platform, app_version, country, feature_state}` or `nil` when the usage analytics know nothing of the
  installation. `platform` is lower-case, `app_version` the current version, `country` the ISO code of the newest
  session that has one (`""` without geo data), `feature_state` the map of `FeatureState` (key => boolean).
  """
  @spec installation_targeting(String.t(), String.t(), String.t()) :: map() | nil
  def installation_targeting(tenant_id, app_id, installation_id) when is_binary(tenant_id) and is_binary(app_id) do
    id = installation_id |> to_string() |> String.trim() |> String.downcase()

    if Regex.match?(@installation_id, id) do
      SQL.run(tenant_id, fn ->
        case sql(
               "SELECT platform, current_version, feature_state FROM pa_installations WHERE app_id = $1 AND installation_id = $2",
               [app_id, id]
             ) do
          [row] ->
            %{
              platform: String.downcase(row["platform"] || ""),
              app_version: row["current_version"] || "",
              country: latest_country(app_id, id),
              feature_state: row["feature_state"] || %{}
            }

          _ ->
            nil
        end
      end)
    end
  end

  defp latest_country(app_id, id) do
    case sql(
           """
           SELECT country_code FROM pa_sessions
           WHERE app_id = $1 AND installation_id = $2 AND country_code <> ''
           ORDER BY last_event_at DESC LIMIT 1
           """,
           [app_id, id]
         ) do
      [%{"country_code" => code}] when is_binary(code) -> String.upcase(code)
      _ -> ""
    end
  end

  defp installation_snapshot(app_id, id, session, event_limit, error_limit) do
    case sql(
           """
           SELECT platform, current_version, current_build, first_version, os_name, os_version, is_debug,
                  last_seen_at, feature_state, feature_state_at
           FROM pa_installations WHERE app_id = $1 AND installation_id = $2
           """,
           [app_id, id]
         ) do
      [row] ->
        own_session =
          session != "" and
            sql(
              "SELECT device_model FROM pa_sessions WHERE app_id = $1 AND session_id = $2 AND installation_id = $3",
              [app_id, session, id]
            )

        %{
          platform: row["platform"],
          app_version: row["current_version"],
          app_build: row["current_build"],
          first_version: row["first_version"],
          os_name: row["os_name"],
          os_version: row["os_version"],
          is_debug: row["is_debug"],
          last_seen_at: utc(row["last_seen_at"]),
          device_model: device_model(own_session),
          feature_state: row["feature_state"] || %{},
          feature_state_at: utc(row["feature_state_at"]),
          recent_events: recent_events(app_id, session, own_session, event_limit),
          recent_errors: recent_errors(app_id, id, error_limit)
        }

      _ ->
        nil
    end
  end

  defp utc(%NaiveDateTime{} = at), do: DateTime.from_naive!(at, "Etc/UTC")
  defp utc(other), do: other

  defp device_model([%{"device_model" => model}]), do: model
  defp device_model(_), do: ""

  defp recent_events(app_id, session, [_], limit) when limit > 0 do
    rows =
      sql(
        "SELECT event_name, event_at FROM pa_events WHERE app_id = $1 AND session_id = $2 " <>
          "ORDER BY event_at DESC, received_at DESC LIMIT $3",
        [app_id, session, limit]
      )

    Enum.map(rows, &%{name: &1["event_name"], at: utc(&1["event_at"])})
  end

  defp recent_events(_app_id, _session, _own_session, _limit), do: []

  defp recent_errors(_app_id, _id, 0), do: []

  defp recent_errors(app_id, id, limit) do
    rows =
      sql(
        """
        SELECT x.id, x.error_type, x.message, x.severity, x.kind, x.app_version, x.occurred_at
        FROM pa_errors x JOIN pa_sessions s ON s.app_id = x.app_id AND s.session_id = x.session_id
        WHERE x.app_id = $1 AND s.installation_id = $2
        ORDER BY x.occurred_at DESC, x.received_at DESC LIMIT $3
        """,
        [app_id, id, limit]
      )

    Enum.map(rows, fn row ->
      %{
        id: row["id"],
        error_type: row["error_type"],
        message: String.slice(row["message"] || "", 0, @context_message_chars),
        severity: row["severity"],
        kind: row["kind"],
        app_version: row["app_version"],
        occurred_at: utc(row["occurred_at"])
      }
    end)
  end

  @doc """
  Features linked to a feature request (`pa_features.feature_request_id`) with their current activation and usage in
  the last 30 days: `[%{key, label, app_id, enabled, reporting, share_reporting, usage_count, usage_installations}]`.
  """
  def feature_request_usage(%Actor{} = actor, feature_request_id, opts \\ []) when is_binary(feature_request_id) do
    require Ash.Query

    Feature
    |> Ash.Query.filter(feature_request_id == ^feature_request_id and not is_nil(app_id))
    |> Ash.read!(MetriOwl.Tenancy.opts(actor))
    |> Enum.group_by(& &1.app_id)
    |> Enum.flat_map(fn {app_id, features} ->
      filters = Filters.parse(%{"app" => app_id, "range" => "30d"}, Keyword.get(opts, :today, Filters.today()))
      keys = Enum.map(features, & &1.key)

      case Features.adoption(actor, filters, opts) do
        %{features: rows} ->
          rows
          |> Enum.filter(&(&1.key in keys))
          |> Enum.map(
            &Map.take(&1, [
              :key,
              :label,
              :app_id,
              :enabled,
              :reporting,
              :share_reporting,
              :usage_count,
              :usage_installations
            ])
          )

        _ ->
          []
      end
    end)
  rescue
    _ -> []
  end

  @doc """
  `feature_request_usage/3` for many requests at once: `%{feature_request_id => [row]}` (requests without linked
  features are absent). One adoption read per app that has linked features.
  """
  def feature_request_usage_map(%Actor{} = actor, request_ids, opts \\ []) when is_list(request_ids) do
    require Ash.Query

    if request_ids == [] do
      %{}
    else
      features =
        Feature
        |> Ash.Query.filter(feature_request_id in ^request_ids and not is_nil(app_id))
        |> Ash.read!(MetriOwl.Tenancy.opts(actor))

      features
      |> Enum.group_by(& &1.app_id)
      |> Enum.flat_map(fn {app_id, linked} ->
        filters = Filters.parse(%{"app" => app_id, "range" => "30d"}, Keyword.get(opts, :today, Filters.today()))
        rows = (Features.adoption(actor, filters, opts) || %{features: []}).features |> Map.new(&{&1.id, &1})

        for f <- linked,
            row = rows[f.id],
            do:
              {f.feature_request_id,
               Map.take(row, [
                 :key,
                 :label,
                 :app_id,
                 :enabled,
                 :reporting,
                 :share_reporting,
                 :usage_count,
                 :usage_installations
               ])}
      end)
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    end
  rescue
    _ -> %{}
  end
end
