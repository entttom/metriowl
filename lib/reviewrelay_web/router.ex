defmodule ReviewRelayWeb.Router do
  @moduledoc """
  Router. Routes are contributed per area by `ReviewRelayWeb.Routes.<Area>` (see their moduledocs); this file only
  defines pipelines, scopes and live sessions.
  """
  use ReviewRelayWeb, :router

  import ReviewRelayWeb.UserAuth, only: [fetch_current_actor: 2]
  require ReviewRelayWeb.Routes

  pipeline :browser do
    plug :accepts, ["html"]
    plug ReviewRelayWeb.Plugs.Session
    plug ReviewRelayWeb.Plugs.ClientIPSession
    plug ReviewRelayWeb.Plugs.Locale
    plug :fetch_live_flash
    plug :put_root_layout, html: {ReviewRelayWeb.Layouts, :root}
    plug :protect_from_forgery

    plug :put_secure_browser_headers, %{
      "content-security-policy" =>
        "default-src 'self'; base-uri 'self'; object-src 'none'; frame-ancestors 'none'; form-action 'self'"
    }

    plug ReviewRelayWeb.Plugs.SecurityHeaders, csp: :page
    plug :fetch_current_actor
    plug ReviewRelayWeb.Plugs.NotificationLocale
  end

  # JSON endpoints used by our own pages (passkeys, offline sync, push subscribe, logout …): session + origin check.
  pipeline :session_api do
    plug :accepts, ["json", "html"]
    plug ReviewRelayWeb.Plugs.RequestOrigin
    plug ReviewRelayWeb.Plugs.Session
    plug ReviewRelayWeb.Plugs.Locale
    plug :fetch_flash

    plug :put_secure_browser_headers, %{
      "content-security-policy" =>
        "default-src 'self'; base-uri 'self'; object-src 'none'; frame-ancestors 'none'; form-action 'self'"
    }

    plug ReviewRelayWeb.Plugs.SecurityHeaders, csp: :baseline
    plug :fetch_current_actor
  end

  # Machine endpoints (REST v1, MCP, telemetry ingest, Slack callbacks, health): token or signature auth only.
  pipeline :machine_api do
    # No content negotiation (the TS routes never answered 406): webhook senders, Slack and MCP clients send arbitrary
    # Accept headers; the responses are JSON regardless.
    plug :put_format, "json"
    plug ReviewRelayWeb.Plugs.SecurityHeaders, csp: :baseline
  end

  # OAuth discovery of the MCP endpoint (RFC 9728, RFC 8414) at the root, where clients look for it.
  scope "/.well-known" do
    pipe_through :machine_api

    get "/oauth-protected-resource", ReviewRelayWeb.OAuthController, :protected_resource
    get "/oauth-protected-resource/*path", ReviewRelayWeb.OAuthController, :protected_resource
    get "/oauth-authorization-server", ReviewRelayWeb.OAuthController, :authorization_server
    options "/*path", ReviewRelayWeb.OAuthController, :preflight
  end

  scope "/api" do
    pipe_through :machine_api

    get "/health", ReviewRelayWeb.HealthController, :show

    ReviewRelayWeb.Routes.all(:machine_api)
  end

  scope "/api" do
    pipe_through :session_api

    ReviewRelayWeb.Routes.all(:session_api)
  end

  scope "/" do
    pipe_through :browser

    ReviewRelayWeb.Routes.all(:browser)

    live_session :public,
      on_mount: [{ReviewRelayWeb.UserAuth, :mount_current}, ReviewRelayWeb.LiveHooks],
      layout: false do
      ReviewRelayWeb.Routes.all(:public_live)
    end

    live_session :tenant,
      on_mount: [{ReviewRelayWeb.UserAuth, :require_user}, ReviewRelayWeb.LiveHooks] do
      ReviewRelayWeb.Routes.all(:tenant_live)
    end

    live_session :tenant_admin,
      on_mount: [{ReviewRelayWeb.UserAuth, :require_admin}, ReviewRelayWeb.LiveHooks] do
      ReviewRelayWeb.Routes.all(:tenant_admin_live)
    end

    live_session :server,
      on_mount: [{ReviewRelayWeb.UserAuth, :require_server_admin}, ReviewRelayWeb.LiveHooks] do
      ReviewRelayWeb.Routes.all(:server_live)
    end
  end

  if Application.compile_env(:reviewrelay, :dev_routes) do
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: ReviewRelayWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end
end
