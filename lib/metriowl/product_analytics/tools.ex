defmodule MetriOwl.ProductAnalytics.Tools do
  @moduledoc """
  Read-only MCP tools of the product analytics area, registered by `MetriOwl.Public.MCP` (interface module; the
  MCP endpoint stays in the Public area). Every tool needs the scope `usage:read` (besides the endpoint scope
  `analytics:read`) and runs with the token's actor, so app access is the same as on the dashboard and in REST.

  Arguments follow the REST filters: `appId`, `range` (see `MetriOwl.ProductAnalytics.Filters`), `from`, `to` (ISO
  dates), `platform`, `version`, `os`, `debug` (`1` or `only`), `eventName`, `device`, `country`, `region`, `browser`.
  Results use camelCase keys.
  """

  alias MetriOwl.ProductAnalytics.{
    Errors,
    Events,
    Features,
    Filters,
    Live,
    Metrics,
    RetentionAnalysis,
    Sessions,
    Signals
  }

  @filters %{
    appId: %{type: "string", description: "MetriOwl app id (see usage_apps)"},
    range: %{
      type: "string",
      enum: ~w(24h 48h today yesterday 1d 7d 14d 30d month last_month 90d 180d 365d all custom)
    },
    from: %{type: "string", description: "ISO date, with range=custom"},
    to: %{type: "string", description: "ISO date, with range=custom"},
    platform: %{type: "string"},
    version: %{type: "string", description: "App version"},
    os: %{type: "string", description: "OS name as sent by the SDK (iOS, iPadOS, macOS, Android, Windows, …)"},
    debug: %{type: "string", enum: ["1", "only"], description: "1 = include debug builds, only = only debug builds"},
    eventName: %{type: "string", description: "Only events of this name (and their sessions/installations/users)"},
    device: %{type: "string", description: "Device model"},
    country: %{type: "string", description: "ISO 3166-1 alpha-2 country code (only with GeoIP enabled)"},
    region: %{type: "string", description: "Region name (only with GeoIP city data)"},
    browser: %{type: "string", description: "Browser (web SDK)"}
  }

  @tools [
    %{
      name: "usage_apps",
      scopes: ["usage:read"],
      description: "List accessible apps and whether product analytics data arrives. Requires usage:read scope.",
      inputSchema: %{type: "object", properties: %{}}
    },
    %{
      name: "usage_overview",
      scopes: ["usage:read"],
      description:
        "Usage overview of a period: active, new and returning installations, sessions, events, events per session and the change against the previous period. Requires usage:read scope.",
      inputSchema: %{type: "object", properties: @filters}
    },
    %{
      name: "usage_active_installations",
      scopes: ["usage:read"],
      description:
        "Distinct active installations in the last 1, 7, 30 and 90 UTC days up to `to` (default today), plus the daily active installations of the range. Requires usage:read scope.",
      inputSchema: %{type: "object", properties: @filters}
    },
    %{
      name: "usage_events",
      scopes: ["usage:read"],
      description:
        "Most frequent events of a period with counts, sessions and installations; with `event` also its daily series, property values and statistics of numeric properties (sum, average, median, min, max). Requires usage:read scope.",
      inputSchema: %{type: "object", properties: Map.put(@filters, :event, %{type: "string"})}
    },
    %{
      name: "usage_features",
      scopes: ["usage:read"],
      description:
        "Feature adoption of one app: installations with the feature enabled from the last known feature_state, share, stale states, usage events, and the share per app version. Requires usage:read scope.",
      inputSchema: %{type: "object", properties: @filters, required: ["appId"]}
    },
    %{
      name: "usage_versions",
      scopes: ["usage:read"],
      description:
        "Usage by app version and by build number (active installations, share, sessions, events) and, for one app, the newest versions with usage before/after their first appearance. Requires usage:read scope.",
      inputSchema: %{type: "object", properties: @filters}
    },
    %{
      name: "usage_live",
      scopes: ["usage:read"],
      description:
        "Live view of the last 30 minutes: sessions active in the last 5 minutes, events per minute, recent sessions and events (shortened session ids, no installation ids). Requires usage:read scope.",
      inputSchema: %{type: "object", properties: Map.take(@filters, [:appId])}
    },
    %{
      name: "usage_retention",
      scopes: ["usage:read"],
      description:
        "Day 1/7/30 retention of installation cohorts (installations first seen on a UTC day). Requires usage:read scope.",
      inputSchema: %{type: "object", properties: @filters}
    },
    %{
      name: "usage_breakdown",
      scopes: ["usage:read"],
      description:
        "Usage by country, region, browser, device, OS, platform, app version or build (`by`): active installations, share, sessions, events. Countries and regions only with GeoIP enabled. Requires usage:read scope.",
      inputSchema: %{
        type: "object",
        properties:
          Map.put(@filters, :by, %{
            type: "string",
            enum: ~w(country region browser device os platform version build)
          }),
        required: ["by"]
      }
    },
    %{
      name: "usage_sessions",
      scopes: ["usage:read"],
      description:
        "Past sessions of a period (50 per page, newest first) with duration, events, version, OS, device and country; with `appId` and `sessionId` the timeline of one session (events with the time between them, error reports). Requires usage:read scope.",
      inputSchema: %{
        type: "object",
        properties: Map.merge(@filters, %{page: %{type: "integer"}, sessionId: %{type: "string"}})
      }
    },
    %{
      name: "usage_errors",
      scopes: ["usage:read"],
      description:
        "Error reports of the apps (Aptabase trackError) grouped by error, with count, affected sessions and users, versions and last occurrence; with `fingerprint` the single reports, with `appId` and `errorId` one report with its stack trace. Requires usage:read scope.",
      inputSchema: %{
        type: "object",
        properties:
          Map.merge(@filters, %{
            errorType: %{type: "string"},
            severity: %{type: "string", enum: ["fatal", "error"]},
            kind: %{type: "string", enum: ["crash", "unhandled", "taskException", "handled"]},
            fingerprint: %{type: "string"},
            errorId: %{type: "string"},
            page: %{type: "integer"}
          })
      }
    }
  ]

  @names Enum.map(@tools, & &1.name)

  @doc "Tool descriptors including their scopes."
  def definitions, do: @tools

  @doc "True for a tool of this area."
  def tool?(name), do: name in @names

  @doc "Runs a tool whose scopes were checked. `{:ok, value}` or `{:error, message}`."
  def call(name, args, actor) when is_map(args) do
    filters = Metrics.resolve(actor, Filters.parse(stringify(args)))

    case run(name, actor, filters, stringify(args)) do
      nil -> {:error, "App not found or not authorized"}
      {:error, message} -> {:error, message}
      value -> {:ok, MetriOwl.ProductAnalytics.JSON.camelize(value)}
    end
  end

  def call(name, _args, actor), do: call(name, %{}, actor)

  defp run("usage_apps", actor, _filters) do
    Enum.map(
      Metrics.apps(actor),
      &%{appId: &1.app.id, name: &1.app.name, hasData: &1.has_data, lastEventAt: &1.last_event_at}
    )
  end

  defp run("usage_overview", actor, filters), do: Metrics.overview(actor, filters)

  defp run("usage_active_installations", actor, filters) do
    case Metrics.overview(actor, filters) do
      nil ->
        nil

      overview ->
        %{
          windows: overview.windows,
          until: filters.to,
          daily:
            Enum.map(Metrics.daily(actor, filters), &Map.take(&1, [:date, :active_installations, :new_installations])),
          series:
            Enum.map(
              Metrics.series(actor, filters),
              &Map.take(&1, [:date, :users, :sessions, :events, :active_installations, :new_installations])
            ),
          note: "Distinct installations per window; daily values must not be summed."
        }
    end
  end

  defp run("usage_events", actor, filters) do
    if Metrics.overview(actor, filters) do
      %{
        top: Events.top(actor, filters, limit: 50),
        series: if(filters.event, do: Events.series_buckets(actor, filters)),
        properties: if(filters.event, do: Events.properties(actor, filters)),
        numeric: if(filters.event, do: Events.numeric_properties(actor, filters))
      }
    end
  end

  defp run("usage_features", _actor, %{app_id: nil}), do: {:error, "appId is required"}

  defp run("usage_features", actor, filters) do
    case Features.adoption(actor, filters) do
      nil -> nil
      adoption -> Map.put(adoption, :by_version, Features.by_version(actor, filters))
    end
  end

  defp run("usage_versions", actor, filters) do
    if Metrics.overview(actor, filters) do
      releases =
        if filters.app_id do
          actor
          |> Signals.versions(filters.app_id)
          |> Enum.map(&Signals.release_usage(actor, filters.app_id, &1.version))
          |> Enum.reject(&is_nil/1)
        end

      %{
        breakdown: Metrics.breakdown(actor, filters, :app_version),
        builds: Metrics.breakdown(actor, filters, :app_build),
        releases: releases
      }
    end
  end

  defp run("usage_retention", actor, filters), do: RetentionAnalysis.cohorts(actor, filters)
  defp run("usage_live", actor, filters), do: Live.snapshot(actor, filters)
  defp run(_name, _actor, _filters), do: {:error, "Unknown tool"}

  @breakdowns %{
    "country" => :country_code,
    "region" => :region_name,
    "browser" => :engine_name,
    "device" => :device_model,
    "os" => :os_version,
    "platform" => :platform,
    "version" => :app_version,
    "build" => :app_build
  }

  defp run("usage_breakdown", actor, filters, %{"by" => by}) when is_map_key(@breakdowns, by) do
    if Metrics.overview(actor, filters), do: Metrics.breakdown(actor, filters, Map.fetch!(@breakdowns, by))
  end

  defp run("usage_breakdown", _actor, _filters, _args),
    do: {:error, "by must be one of #{Enum.join(Map.keys(@breakdowns), ", ")}"}

  defp run("usage_sessions", actor, %{app_id: app_id}, %{"sessionId" => sid}) when is_binary(app_id) and is_binary(sid),
    do: Sessions.timeline(actor, app_id, sid)

  defp run("usage_sessions", actor, filters, args), do: Sessions.list(actor, filters, page: page(args))

  defp run("usage_errors", actor, %{app_id: app_id}, %{"errorId" => id}) when is_binary(app_id) and is_binary(id),
    do: Errors.get(actor, app_id, id)

  defp run("usage_errors", actor, filters, args) do
    opts = [
      error_type: args["errorType"],
      severity: args["severity"],
      kind: args["kind"],
      fingerprint: args["fingerprint"],
      limit: 50,
      offset: (page(args) - 1) * 50
    ]

    if args["fingerprint"], do: Errors.list(actor, filters, opts), else: Errors.groups(actor, filters, opts)
  end

  defp run(name, actor, filters, _args), do: run(name, actor, filters)

  defp page(args) do
    case args["page"] do
      n when is_integer(n) and n >= 1 and n <= 1000 -> n
      s when is_binary(s) -> MetriOwlWeb.ProductAnalyticsLive.ErrorsTab.page(s)
      _ -> 1
    end
  end

  defp stringify(map) do
    Map.new(map, fn
      {k, v} when is_binary(v) -> {to_string(k), v}
      {k, v} when is_boolean(v) -> {to_string(k), to_string(v)}
      {k, v} -> {to_string(k), if(is_number(v), do: to_string(v), else: nil)}
    end)
  end
end
