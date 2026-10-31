defmodule RevadraWeb.Router do
  @moduledoc """
  Router. Routes are contributed per area by `RevadraWeb.Routes.<Area>` (see their moduledocs); this file only
  defines pipelines, scopes and live sessions.
  """
  use RevadraWeb, :router

  import RevadraWeb.UserAuth, only: [fetch_current_actor: 2]
  require RevadraWeb.Routes

  pipeline :browser do
    plug :accepts, ["html"]
    plug RevadraWeb.Plugs.Session
    plug RevadraWeb.Plugs.ClientIPSession
    plug RevadraWeb.Plugs.Locale
    plug :fetch_live_flash
    plug :put_root_layout, html: {RevadraWeb.Layouts, :root}
    plug :protect_from_forgery

    plug :put_secure_browser_headers, %{
      "content-security-policy" =>
        "default-src 'self'; base-uri 'self'; object-src 'none'; frame-ancestors 'none'; form-action 'self'"
    }

    plug RevadraWeb.Plugs.SecurityHeaders, csp: :page
    plug :fetch_current_actor
  end

  # JSON endpoints used by our own pages (passkeys, offline sync, push subscribe, logout …): session + origin check.
  pipeline :session_api do
    plug :accepts, ["json", "html"]
    plug RevadraWeb.Plugs.RequestOrigin
    plug RevadraWeb.Plugs.Session
    plug RevadraWeb.Plugs.Locale
    plug :fetch_flash

    plug :put_secure_browser_headers, %{
      "content-security-policy" =>
        "default-src 'self'; base-uri 'self'; object-src 'none'; frame-ancestors 'none'; form-action 'self'"
    }

    plug RevadraWeb.Plugs.SecurityHeaders, csp: :baseline
    plug :fetch_current_actor
  end

  # Machine endpoints (REST v1, MCP, telemetry ingest, Slack callbacks, health): token or signature auth only.
  pipeline :machine_api do
    plug :accepts, ["json"]
    plug RevadraWeb.Plugs.SecurityHeaders, csp: :baseline
  end

  scope "/api" do
    pipe_through :machine_api

    get "/health", RevadraWeb.HealthController, :show

    RevadraWeb.Routes.all(:machine_api)
  end

  scope "/api" do
    pipe_through :session_api

    RevadraWeb.Routes.all(:session_api)
  end

  scope "/" do
    pipe_through :browser

    RevadraWeb.Routes.all(:browser)

    live_session :public,
      on_mount: [{RevadraWeb.UserAuth, :mount_current}, RevadraWeb.LiveHooks],
      layout: false do
      RevadraWeb.Routes.all(:public_live)
    end

    live_session :tenant,
      on_mount: [{RevadraWeb.UserAuth, :require_user}, RevadraWeb.LiveHooks] do
      RevadraWeb.Routes.all(:tenant_live)
    end

    live_session :tenant_admin,
      on_mount: [{RevadraWeb.UserAuth, :require_admin}, RevadraWeb.LiveHooks] do
      RevadraWeb.Routes.all(:tenant_admin_live)
    end

    live_session :server,
      on_mount: [{RevadraWeb.UserAuth, :require_server_admin}, RevadraWeb.LiveHooks] do
      RevadraWeb.Routes.all(:server_live)
    end
  end

  if Application.compile_env(:revadra, :dev_routes) do
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: RevadraWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end
end
