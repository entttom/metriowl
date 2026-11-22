defmodule ReviewRelayWeb.Routes.ProductAnalytics do
  @moduledoc """
  Routes of the Product Analytics area (see `ReviewRelayWeb.Routes.Public` for the macro contract):

    * `/usage` (tabs `?tab=overview|events|features|retention`), `/usage/apps/:id` (app overview: reviews, downloads,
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
      live "/usage", ReviewRelayWeb.ProductAnalyticsLive.Dashboard, :index
      live "/usage/setup", ReviewRelayWeb.ProductAnalyticsLive.Setup, :index
      live "/usage/apps/:id", ReviewRelayWeb.ProductAnalyticsLive.AppOverview, :show
    end
  end

  defmacro tenant_admin_live do
    quote do
      live "/settings/usage", ReviewRelayWeb.ProductAnalyticsLive.Settings, :index
    end
  end

  defmacro server_live, do: quote(do: nil)
  defmacro browser, do: quote(do: nil)

  defmacro session_api do
    quote do
      get "/usage/export", ReviewRelayWeb.ProductAnalytics.ExportController, :export
      get "/usage/export/raw", ReviewRelayWeb.ProductAnalytics.ExportController, :raw
    end
  end

  defmacro machine_api do
    quote do
      post "/v0/event", ReviewRelayWeb.ProductAnalytics.IngestController, :event
      post "/v0/events", ReviewRelayWeb.ProductAnalytics.IngestController, :events
      post "/v0/error", ReviewRelayWeb.ProductAnalytics.IngestController, :error
      get "/v0/feature-flags", ReviewRelayWeb.ProductAnalytics.IngestController, :flags
      get "/v0/feature-flags/:key", ReviewRelayWeb.ProductAnalytics.IngestController, :flags
      get "/v1/usage/apps", ReviewRelayWeb.API.V1.UsageController, :apps
      get "/v1/usage/overview", ReviewRelayWeb.API.V1.UsageController, :overview
      get "/v1/usage/daily", ReviewRelayWeb.API.V1.UsageController, :daily
      get "/v1/usage/events", ReviewRelayWeb.API.V1.UsageController, :events
      get "/v1/usage/features", ReviewRelayWeb.API.V1.UsageController, :features
      get "/v1/usage/versions", ReviewRelayWeb.API.V1.UsageController, :versions
      get "/v1/usage/retention", ReviewRelayWeb.API.V1.UsageController, :retention
      get "/v1/usage/live", ReviewRelayWeb.API.V1.UsageController, :live
    end
  end
end
