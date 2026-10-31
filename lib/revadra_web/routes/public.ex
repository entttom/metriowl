defmodule RevadraWeb.Routes.Public do
  @moduledoc """
  Routes of the Public area. The router expands these macros inside fixed scopes and live sessions, so every area
  owns exactly one routes file. Use fully qualified module names (the router scopes have no alias).

    * `public_live/0` – live_session :public (no login required, e.g. login pages, public links)
    * `tenant_live/0` – live_session :tenant (any signed-in tenant user)
    * `tenant_admin_live/0` – live_session :tenant_admin (tenant admins only)
    * `server_live/0` – live_session :server (server administrators)
    * `browser/0` – controllers in the :browser pipeline (HTML, session, CSRF token)
    * `session_api/0` – controllers in the :session_api pipeline (JSON, session, origin check, under /api)
    * `machine_api/0` – controllers in the :machine_api pipeline (JSON, no session/CSRF; token/signature auth)
  """

  defmacro public_live do
    quote do
      live "/help/:tenant/:token", RevadraWeb.PublicLive.Handoff, :show
    end
  end

  defmacro tenant_live, do: quote(do: nil)
  defmacro tenant_admin_live, do: quote(do: nil)
  defmacro server_live, do: quote(do: nil)

  defmacro browser do
    quote do
      get "/share/evidence/:tenant/:token", RevadraWeb.Public.EvidenceShareController, :show
      post "/share/evidence/:tenant/:token", RevadraWeb.Public.EvidenceShareController, :unlock
      get "/share/evidence/:tenant", RevadraWeb.Public.EvidenceShareController, :missing_token
      post "/share/evidence/:tenant", RevadraWeb.Public.EvidenceShareController, :missing_token
    end
  end

  defmacro session_api do
    quote do
      get "/live", RevadraWeb.LiveRevisionController, :show
      post "/public/handoff/:tenant/:token", RevadraWeb.Public.HandoffController, :submit
    end
  end

  defmacro machine_api do
    quote do
      get "/v1/reviews", RevadraWeb.API.V1.ReviewsController, :index
      get "/v1/analytics", RevadraWeb.API.V1.AnalyticsController, :index
      get "/v1/incidents", RevadraWeb.API.V1.IncidentsController, :index
      post "/v1/reviews/:id/notes", RevadraWeb.API.V1.NotesController, :create
      post "/v1/reviews/:id/responses", RevadraWeb.API.V1.ResponsesController, :create
      post "/mcp", RevadraWeb.MCPController, :handle
      post "/telemetry/ingest/:tenant/:integration_id", RevadraWeb.TelemetryIngestController, :create
    end
  end
end
