defmodule MetriOwlWeb.API.V1.UsageController do
  @moduledoc """
  Read-only product analytics over REST (bearer token with scope `usage:read` and `X-MetriOwl-Tenant`, like every
  `/api/v1` endpoint). The token acts as its user: app access and tenant are those of the user, exactly as on the
  dashboard. Analytics app keys (`A-SH-…`) are never accepted here.

  | Endpoint | Query | Result (`data`) |
  |---|---|---|
  | `GET /api/v1/usage/apps` | – | apps with `hasData`, `lastEventAt` |
  | `GET /api/v1/usage/overview` | filters | current/previous period, change, active installations 1/7/30/90 days |
  | `GET /api/v1/usage/daily` | filters | one row per UTC day |
  | `GET /api/v1/usage/events` | filters, `event`, `propKey`, `propValue` | top events (+ `series`, `properties`, `numeric` for `event`) |
  | `GET /api/v1/usage/features` | filters, `appId` required | adoption, by version |
  | `GET /api/v1/usage/versions` | filters, `by=build` | breakdown by app version (or version and build) |
  | `GET /api/v1/usage/live` | `appId`, `debug` | last 30 minutes: active sessions, events per minute, recent sessions/events |
  | `GET /api/v1/usage/retention` | filters | cohorts and day 1/7/30 summary |
  | `GET /api/v1/usage/series` | filters, `g` | buckets (hour/day/week/month) with users, sessions, events, installations |
  | `GET /api/v1/usage/breakdown` | filters, `by` (`country`, `region`, `browser`, `device`, `os`, `platform`, `version`, `build`) | breakdown |
  | `GET /api/v1/usage/sessions` | filters, `page` | past sessions, 50 per page |
  | `GET /api/v1/usage/sessions/:appId/:sessionId` | – | one session: events with gaps, error reports |
  | `GET /api/v1/usage/errors` | filters, `errorType`, `severity`, `kind`, `fingerprint`, `page` | error groups (with `fingerprint`: the reports) |
  | `GET /api/v1/usage/errors/:appId/:id` | – | one error report with stack trace |

  Filters: `appId`, `range` (see `MetriOwl.ProductAnalytics.Filters`: `24h`, `today`, `7d`, `30d`, `month`, `all`,
  `custom` …), `from`/`to` (ISO dates, with `custom`), `platform`, `version`, `os`, `debug` (`1` or `only`),
  `eventName`, `device`, `country`, `region`, `browser`, `g` (granularity). An app the token may not access answers
  404. Keys are camelCase.
  """
  use MetriOwlWeb, :controller

  import MetriOwlWeb.Public.APIHelpers

  alias MetriOwl.ProductAnalytics.{Errors, Events, Features, Filters, Live, Metrics, RetentionAnalysis, Sessions}

  @scope "usage:read"

  def apps(conn, _params) do
    with_actor(conn, fn actor ->
      data =
        Enum.map(Metrics.apps(actor), fn row ->
          %{appId: row.app.id, name: row.app.name, hasData: row.has_data, lastEventAt: row.last_event_at}
        end)

      {:ok, data}
    end)
  end

  def overview(conn, params), do: read(conn, params, &Metrics.overview/2)
  def daily(conn, params), do: read(conn, params, &guard(Metrics.overview(&1, &2), fn -> Metrics.daily(&1, &2) end))

  def events(conn, params) do
    read(conn, params, fn actor, filters ->
      guard(Metrics.overview(actor, filters), fn ->
        %{
          top: Events.top(actor, filters),
          series: if(filters.event, do: Events.series_buckets(actor, filters)),
          properties: if(filters.event, do: Events.properties(actor, filters)),
          numeric: if(filters.event, do: Events.numeric_properties(actor, filters))
        }
      end)
    end)
  end

  def features(conn, %{"appId" => app_id} = params) when is_binary(app_id) and app_id != "" do
    read(conn, params, fn actor, filters ->
      case Features.adoption(actor, filters) do
        nil -> nil
        adoption -> Map.put(adoption, :by_version, Features.by_version(actor, filters))
      end
    end)
  end

  def features(conn, _params),
    do: json_resp(conn, 400, %{error: "app_required", detail: "The query parameter appId is required."})

  def versions(conn, params) do
    dimension = if params["by"] == "build", do: :app_build, else: :app_version
    read(conn, params, &guard(Metrics.overview(&1, &2), fn -> Metrics.breakdown(&1, &2, dimension) end))
  end

  def live(conn, params), do: read(conn, params, &Live.snapshot/2)

  def retention(conn, params), do: read(conn, params, &RetentionAnalysis.cohorts/2)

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

  def breakdown(conn, %{"by" => by} = params) when is_map_key(@breakdowns, by) do
    dimension = Map.fetch!(@breakdowns, by)
    read(conn, params, &guard(Metrics.overview(&1, &2), fn -> Metrics.breakdown(&1, &2, dimension) end))
  end

  def breakdown(conn, _params) do
    json_resp(conn, 400, %{
      error: "invalid_by",
      detail: "The query parameter by must be one of #{@breakdowns |> Map.keys() |> Enum.sort() |> Enum.join(", ")}."
    })
  end

  @doc "Time series in the granularity `g` (hour, day, week, month; default from the range)."
  def series(conn, params), do: read(conn, params, &guard(Metrics.overview(&1, &2), fn -> Metrics.series(&1, &2) end))

  def sessions(conn, params) do
    read(conn, params, fn actor, filters -> Sessions.list(actor, filters, page: page(params)) end)
  end

  def session(conn, %{"app_id" => app_id, "session_id" => session_id}) do
    with_actor(conn, fn actor ->
      case Sessions.timeline(actor, app_id, session_id) do
        nil -> :not_found
        data -> {:ok, data}
      end
    end)
  end

  def errors(conn, params) do
    opts = [
      error_type: params["errorType"],
      severity: params["severity"],
      kind: params["kind"],
      fingerprint: params["fingerprint"],
      limit: 50,
      offset: (page(params) - 1) * 50
    ]

    read(conn, params, fn actor, filters ->
      if params["fingerprint"],
        do: Errors.list(actor, filters, opts),
        else: Errors.groups(actor, filters, opts)
    end)
  end

  def error(conn, %{"app_id" => app_id, "id" => id}) do
    with_actor(conn, fn actor ->
      case Errors.get(actor, app_id, id) do
        nil -> :not_found
        data -> {:ok, data}
      end
    end)
  end

  defp page(params) do
    case params["page"] do
      n when is_integer(n) and n >= 1 and n <= 1000 -> n
      s when is_binary(s) -> MetriOwlWeb.ProductAnalyticsLive.ErrorsTab.page(s)
      _ -> 1
    end
  end

  defp guard(nil, _fun), do: nil
  defp guard(_ok, fun), do: fun.()

  defp read(conn, params, fun) do
    with_actor(conn, fn actor ->
      case fun.(actor, MetriOwl.ProductAnalytics.Metrics.resolve(actor, Filters.parse(params))) do
        nil -> :not_found
        data -> {:ok, data}
      end
    end)
  end

  defp with_actor(conn, fun) do
    case authenticate(conn, @scope) do
      {:ok, actor} ->
        case fun.(actor) do
          {:ok, data} -> json_resp(conn, 200, %{data: camelize(data)})
          :not_found -> json_resp(conn, 404, %{error: "not_found", detail: "App not found or not accessible."})
        end

      :error ->
        unauthorized(conn, @scope)
    end
  end

  defp camelize(data), do: MetriOwl.ProductAnalytics.JSON.camelize(data)
end
