defmodule MetriOwlWeb.Routes.ProductAnalytics do
  @moduledoc """
  Routes of the Product Analytics area (see `MetriOwlWeb.Routes.Public` for the macro contract):

    * `/usage` (tabs `?tab=overview|events|sessions|errors|features|retention|live`), `/usage/apps/:id` (app overview: reviews, downloads,
      revenue, usage, releases) – any signed-in user, data filtered by app access
    * `/usage/setup` – SDK guide (iOS/iPadOS, macOS, Android) with this host and, for admins, a real key
    * `/settings/usage` – tenant admins: app keys, feature definitions, retention and limits, SDK setup
    * `GET /api/usage/export` – CSV of the dashboard (session API, audited as `product_analytics.exported`)
    * `POST /api/v0/event`, `/api/v0/events`, `/api/v0/error`, `GET /api/v0/feature-flags(/:key)` – Aptabase-compatible
      ingestion and flags (`App-Key` header)
    * `GET /api/v1/usage/*` – REST (bearer token with scope `usage:read`)
  """

  defmacro public_live, do: quote(do: nil)

  defmacro tenant_live do
    quote do
      live "/usage", MetriOwlWeb.ProductAnalyticsLive.Dashboard, :index
      live "/usage/setup", MetriOwlWeb.ProductAnalyticsLive.Setup, :index
      live "/usage/apps/:id", MetriOwlWeb.ProductAnalyticsLive.AppOverview, :show
    end
  end

  defmacro tenant_admin_live do
    quote do
      live "/settings/usage", MetriOwlWeb.ProductAnalyticsLive.Settings, :index
    end
  end

  defmacro server_live, do: quote(do: nil)
  defmacro browser, do: quote(do: nil)

  defmacro session_api do
    quote do
      get "/usage/export", MetriOwlWeb.ProductAnalytics.ExportController, :export
      get "/usage/export/raw", MetriOwlWeb.ProductAnalytics.ExportController, :raw
    end
  end

  defmacro machine_api do
    quote do
      post "/v0/event", MetriOwlWeb.ProductAnalytics.IngestController, :event
      post "/v0/events", MetriOwlWeb.ProductAnalytics.IngestController, :events
      post "/v0/error", MetriOwlWeb.ProductAnalytics.IngestController, :error
      get "/v0/feature-flags", MetriOwlWeb.ProductAnalytics.IngestController, :flags
      get "/v0/feature-flags/:key", MetriOwlWeb.ProductAnalytics.IngestController, :flags
      get "/v1/usage/apps", MetriOwlWeb.API.V1.UsageController, :apps
      get "/v1/usage/overview", MetriOwlWeb.API.V1.UsageController, :overview
      get "/v1/usage/daily", MetriOwlWeb.API.V1.UsageController, :daily
      get "/v1/usage/events", MetriOwlWeb.API.V1.UsageController, :events
      get "/v1/usage/features", MetriOwlWeb.API.V1.UsageController, :features
      get "/v1/usage/versions", MetriOwlWeb.API.V1.UsageController, :versions
      get "/v1/usage/retention", MetriOwlWeb.API.V1.UsageController, :retention
      get "/v1/usage/live", MetriOwlWeb.API.V1.UsageController, :live
      get "/v1/usage/breakdown", MetriOwlWeb.API.V1.UsageController, :breakdown
      get "/v1/usage/series", MetriOwlWeb.API.V1.UsageController, :series
      get "/v1/usage/sessions", MetriOwlWeb.API.V1.UsageController, :sessions
      get "/v1/usage/sessions/:app_id/:session_id", MetriOwlWeb.API.V1.UsageController, :session
      get "/v1/usage/errors", MetriOwlWeb.API.V1.UsageController, :errors
      get "/v1/usage/errors/:app_id/:id", MetriOwlWeb.API.V1.UsageController, :error
    end
  end
end
