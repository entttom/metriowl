defmodule RevadraWeb.Routes.Insights do
  @moduledoc """
  Routes of the Insights area. The router expands these macros inside fixed scopes and live sessions, so every area
  owns exactly one routes file. Use fully qualified module names (the router scopes have no alias).

    * `public_live/0` – live_session :public (no login required, e.g. login pages, public links)
    * `tenant_live/0` – live_session :tenant (any signed-in tenant user)
    * `tenant_admin_live/0` – live_session :tenant_admin (tenant admins only)
    * `server_live/0` – live_session :server (server administrators)
    * `browser/0` – controllers in the :browser pipeline (HTML, session, CSRF token)
    * `session_api/0` – controllers in the :session_api pipeline (JSON, session, origin check, under /api)
    * `machine_api/0` – controllers in the :machine_api pipeline (JSON, no session/CSRF; token/signature auth)

  Insights pages: `/analytics` (Auswertung) and `/intelligence/analyst`; `/insights` redirects permanently. The admin
  actions of the former `POST /api/intelligence/analyst` and `insights_run` of `POST /api/platform` are LiveView events.
  """

  defmacro public_live, do: quote(do: nil)

  defmacro tenant_live do
    quote do
      live "/analytics", RevadraWeb.InsightsLive.Analytics, :index
      live "/intelligence/analyst", RevadraWeb.InsightsLive.Analyst, :index
    end
  end

  defmacro tenant_admin_live, do: quote(do: nil)
  defmacro server_live, do: quote(do: nil)

  defmacro browser do
    quote do
      get "/insights", RevadraWeb.InsightsRedirectController, :show
    end
  end

  defmacro session_api, do: quote(do: nil)
  defmacro machine_api, do: quote(do: nil)
end
