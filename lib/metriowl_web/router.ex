defmodule MetriOwlWeb.Router do
  @moduledoc """
  Router. Routes are contributed per area by `MetriOwlWeb.Routes.<Area>` (see their moduledocs); this file only
  defines pipelines, scopes and live sessions.
  """
  use MetriOwlWeb, :router

  import MetriOwlWeb.UserAuth, only: [fetch_current_actor: 2]
  require MetriOwlWeb.Routes

  pipeline :browser do
    plug :accepts, ["html"]
    plug MetriOwlWeb.Plugs.Session
    plug MetriOwlWeb.Plugs.ClientIPSession
    plug MetriOwlWeb.Plugs.Locale
    plug :fetch_live_flash
    plug :put_root_layout, html: {MetriOwlWeb.Layouts, :root}
    plug :protect_from_forgery

    plug :put_secure_browser_headers, %{
      "content-security-policy" =>
        "default-src 'self'; base-uri 'self'; object-src 'none'; frame-ancestors 'none'; form-action 'self'"
    }

    plug MetriOwlWeb.Plugs.SecurityHeaders, csp: :page
    plug :fetch_current_actor
    plug MetriOwlWeb.Plugs.NotificationLocale
  end

  # JSON endpoints used by our own pages (passkeys, offline sync, push subscribe, logout …): session + origin check.
  pipeline :session_api do
    plug :accepts, ["json", "html"]
    plug MetriOwlWeb.Plugs.RequestOrigin
    plug MetriOwlWeb.Plugs.Session
    plug MetriOwlWeb.Plugs.Locale
    plug :fetch_flash

    plug :put_secure_browser_headers, %{
      "content-security-policy" =>
        "default-src 'self'; base-uri 'self'; object-src 'none'; frame-ancestors 'none'; form-action 'self'"
    }

    plug MetriOwlWeb.Plugs.SecurityHeaders, csp: :baseline
    plug :fetch_current_actor
  end

  # Machine endpoints (REST v1, MCP, telemetry ingest, Slack callbacks, health): token or signature auth only.
  pipeline :machine_api do
    # No content negotiation (the TS routes never answered 406): webhook senders, Slack and MCP clients send arbitrary
    # Accept headers; the responses are JSON regardless.
    plug :put_format, "json"
    plug MetriOwlWeb.Plugs.SecurityHeaders, csp: :baseline
  end

  # OAuth discovery of the MCP endpoint (RFC 9728, RFC 8414) at the root, where clients look for it.
  scope "/.well-known" do
    pipe_through :machine_api

    get "/oauth-protected-resource", MetriOwlWeb.OAuthController, :protected_resource
    get "/oauth-protected-resource/*path", MetriOwlWeb.OAuthController, :protected_resource
    get "/oauth-authorization-server", MetriOwlWeb.OAuthController, :authorization_server
    options "/*path", MetriOwlWeb.OAuthController, :preflight
  end

  scope "/api" do
    pipe_through :machine_api

    get "/health", MetriOwlWeb.HealthController, :show

    MetriOwlWeb.Routes.all(:machine_api)
  end

  scope "/api" do
    pipe_through :session_api

    MetriOwlWeb.Routes.all(:session_api)
  end

  scope "/" do
    pipe_through :browser

    MetriOwlWeb.Routes.all(:browser)

    live_session :public,
      on_mount: [{MetriOwlWeb.UserAuth, :mount_current}, MetriOwlWeb.LiveHooks],
      layout: false do
      MetriOwlWeb.Routes.all(:public_live)
    end

    live_session :tenant,
      on_mount: [{MetriOwlWeb.UserAuth, :require_user}, MetriOwlWeb.LiveHooks] do
      MetriOwlWeb.Routes.all(:tenant_live)
    end

    live_session :tenant_admin,
      on_mount: [{MetriOwlWeb.UserAuth, :require_admin}, MetriOwlWeb.LiveHooks] do
      MetriOwlWeb.Routes.all(:tenant_admin_live)
    end

    live_session :server,
      on_mount: [{MetriOwlWeb.UserAuth, :require_server_admin}, MetriOwlWeb.LiveHooks] do
      MetriOwlWeb.Routes.all(:server_live)
    end
  end

  if Application.compile_env(:metriowl, :dev_routes) do
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: MetriOwlWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end
end
