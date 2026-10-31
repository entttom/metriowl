defmodule RevadraWeb.Routes.Notifications do
  @moduledoc """
  Routes of the Notifications area. The router expands these macros inside fixed scopes and live sessions, so every area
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
      live "/notifications", RevadraWeb.NotificationsLive.Index, :index
      live "/notification-settings", RevadraWeb.NotificationsLive.Settings, :index
    end
  end

  defmacro tenant_admin_live do
    quote do
      live "/approvals", RevadraWeb.ApprovalsLive.Index, :index
      live "/settings/delivery", RevadraWeb.SettingsLive.Delivery, :index
      live "/telegram", RevadraWeb.SettingsLive.Telegram, :index
    end
  end

  defmacro server_live, do: quote(do: nil)
  defmacro browser, do: quote(do: nil)

  defmacro session_api do
    quote do
      get "/push/public-key", RevadraWeb.PushController, :public_key
      post "/push/subscribe", RevadraWeb.PushController, :subscribe
      post "/push/unsubscribe", RevadraWeb.PushController, :unsubscribe
      get "/collaboration/action", RevadraWeb.CollaborationController, :confirm
      post "/collaboration/action", RevadraWeb.CollaborationController, :perform
    end
  end

  defmacro machine_api do
    quote do
      post "/collaboration/slack/:tenant/:channel_id", RevadraWeb.CollaborationController, :slack
      post "/collaboration/slack/:tenant", RevadraWeb.CollaborationController, :slack_missing_channel
    end
  end
end
