defmodule ReviewRelayWeb.API.V1.UsageController do
  @moduledoc """
  Read-only product analytics over REST (bearer token with scope `usage:read` and `X-ReviewRelay-Tenant`, like every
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

  Filters: `appId`, `range` (`1d`, `7d`, `30d`, `90d`, `180d`, `365d`, `custom`), `from`/`to` (ISO dates, with
  `custom`), `platform`, `version`, `os`, `debug=1`. An app the token may not access answers 404. Keys are camelCase.
  """
  use ReviewRelayWeb, :controller

  import ReviewRelayWeb.Public.APIHelpers

  alias ReviewRelay.ProductAnalytics.{Events, Features, Filters, Live, Metrics, RetentionAnalysis}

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
          series: if(filters.event, do: Events.series(actor, filters)),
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

  defp guard(nil, _fun), do: nil
  defp guard(_ok, fun), do: fun.()

  defp read(conn, params, fun) do
    with_actor(conn, fn actor ->
      case fun.(actor, Filters.parse(params)) do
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

  defp camelize(data), do: ReviewRelay.ProductAnalytics.JSON.camelize(data)
end
