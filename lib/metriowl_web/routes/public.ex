defmodule MetriOwlWeb.Routes.Public do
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
      live "/help/:tenant/:token", MetriOwlWeb.PublicLive.Handoff, :show
    end
  end

  defmacro tenant_live, do: quote(do: nil)
  defmacro tenant_admin_live, do: quote(do: nil)
  defmacro server_live, do: quote(do: nil)

  defmacro browser do
    quote do
      get "/share/evidence/:tenant/:token", MetriOwlWeb.Public.EvidenceShareController, :show
      post "/share/evidence/:tenant/:token", MetriOwlWeb.Public.EvidenceShareController, :unlock
      get "/share/evidence/:tenant", MetriOwlWeb.Public.EvidenceShareController, :missing_token
      post "/share/evidence/:tenant", MetriOwlWeb.Public.EvidenceShareController, :missing_token
    end
  end

  defmacro session_api do
    quote do
      get "/live", MetriOwlWeb.LiveRevisionController, :show
      post "/public/handoff/:tenant/:token", MetriOwlWeb.Public.HandoffController, :submit
    end
  end

  defmacro machine_api do
    quote do
      get "/v1/reviews", MetriOwlWeb.API.V1.ReviewsController, :index
      get "/v1/analytics", MetriOwlWeb.API.V1.AnalyticsController, :index
      get "/v1/incidents", MetriOwlWeb.API.V1.IncidentsController, :index
      post "/v1/reviews/:id/notes", MetriOwlWeb.API.V1.NotesController, :create
      post "/v1/reviews/:id/responses", MetriOwlWeb.API.V1.ResponsesController, :create
      post "/mcp", MetriOwlWeb.MCPController, :handle
      get "/mcp", MetriOwlWeb.MCPController, :method_not_allowed
      delete "/mcp", MetriOwlWeb.MCPController, :method_not_allowed
      post "/telemetry/ingest/:tenant/:integration_id", MetriOwlWeb.TelemetryIngestController, :create
      # Every other /api/v1 endpoint comes from the operation directory (MetriOwl.Public.Operations). Keep this
      # catch-all last: areas expanded after Public must not add /v1 routes.
      get "/v1/openapi.json", MetriOwlWeb.API.V1.OpenAPIController, :show
      get "/v1/meta", MetriOwlWeb.API.V1.MetaController, :show
      match :*, "/v1/*path", MetriOwlWeb.API.V1.OperationController, :dispatch
    end
  end
end
