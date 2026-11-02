defmodule ReviewRelayWeb.Routes.AI do
  @moduledoc """
  Routes of the AI area. The router expands these macros inside fixed scopes and live sessions, so every area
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
  defmacro tenant_live, do: quote(do: nil)

  defmacro tenant_admin_live do
    quote do
      live "/openai", ReviewRelayWeb.AILive.Settings, :index
      live "/openai/access", ReviewRelayWeb.AILive.Settings, :access
      live "/openai/privacy", ReviewRelayWeb.AILive.Settings, :privacy
      live "/openai/pricing", ReviewRelayWeb.AILive.Settings, :pricing
      live "/openai/brand", ReviewRelayWeb.AILive.Settings, :brand
      live "/openai/style", ReviewRelayWeb.AILive.Settings, :style
    end
  end

  defmacro server_live do
    quote do
      live "/server/ai", ReviewRelayWeb.ServerLive.AI, :index
      live "/server/ai/tenants/:id", ReviewRelayWeb.ServerLive.AI, :tenant
    end
  end

  defmacro browser, do: quote(do: nil)
  defmacro session_api, do: quote(do: nil)
  defmacro machine_api, do: quote(do: nil)
end
