defmodule ReviewRelayWeb.Routes.Intelligence do
  @moduledoc """
  Routes of the Intelligence area. The router expands these macros inside fixed scopes and live sessions, so every area
  owns exactly one routes file. Use fully qualified module names (the router scopes have no alias).

    * `public_live/0` – live_session :public (no login required, e.g. login pages, public links)
    * `tenant_live/0` – live_session :tenant (any signed-in tenant user)
    * `tenant_admin_live/0` – live_session :tenant_admin (tenant admins only)
    * `server_live/0` – live_session :server (server administrators)
    * `browser/0` – controllers in the :browser pipeline (HTML, session, CSRF token)
    * `session_api/0` – controllers in the :session_api pipeline (JSON, session, origin check, under /api)
    * `machine_api/0` – controllers in the :machine_api pipeline (JSON, no session/CSRF; token/signature auth)
  """

  defmacro public_live, do: quote(do: nil)

  defmacro tenant_live do
    quote do
      live "/intelligence", ReviewRelayWeb.IntelligenceLive.Index, :index
      live "/intelligence/incidents/:id", ReviewRelayWeb.IntelligenceLive.IncidentShow, :show
      live "/feedback", ReviewRelayWeb.FeedbackLive.Index, :index
    end
  end

  defmacro tenant_admin_live do
    quote do
      live "/intelligence/automation", ReviewRelayWeb.IntelligenceLive.Automation, :index
    end
  end

  defmacro server_live, do: quote(do: nil)

  # Legacy pages that were merged elsewhere (permanent/temporary redirects keeping the query string).
  defmacro browser do
    quote do
      get "/operations", ReviewRelayWeb.IntelligenceRedirectController, :operations
      get "/platform", ReviewRelayWeb.IntelligenceRedirectController, :platform
      get "/insights", ReviewRelayWeb.IntelligenceRedirectController, :insights
      get "/intelligence/advanced", ReviewRelayWeb.IntelligenceRedirectController, :advanced
    end
  end

  defmacro session_api, do: quote(do: nil)
  defmacro machine_api, do: quote(do: nil)
end
