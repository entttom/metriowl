defmodule ReviewRelayWeb.Routes.Notifications do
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
      live "/notifications", ReviewRelayWeb.NotificationsLive.Index, :index
      live "/notification-settings", ReviewRelayWeb.NotificationsLive.Settings, :index
    end
  end

  defmacro tenant_admin_live do
    quote do
      live "/approvals", ReviewRelayWeb.ApprovalsLive.Index, :index
      live "/settings/delivery", ReviewRelayWeb.SettingsLive.Delivery, :index
      live "/settings/delivery/email", ReviewRelayWeb.SettingsLive.Delivery, :email
      live "/settings/delivery/push", ReviewRelayWeb.SettingsLive.Delivery, :push
      live "/telegram", ReviewRelayWeb.SettingsLive.Telegram, :index
      live "/telegram/bots/:id", ReviewRelayWeb.SettingsLive.Telegram, :bot
      live "/telegram/targets/:id", ReviewRelayWeb.SettingsLive.Telegram, :target
    end
  end

  defmacro server_live, do: quote(do: nil)
  defmacro browser, do: quote(do: nil)

  defmacro session_api do
    quote do
      get "/push/public-key", ReviewRelayWeb.PushController, :public_key
      post "/push/subscribe", ReviewRelayWeb.PushController, :subscribe
      post "/push/unsubscribe", ReviewRelayWeb.PushController, :unsubscribe
      get "/collaboration/action", ReviewRelayWeb.CollaborationController, :confirm
      post "/collaboration/action", ReviewRelayWeb.CollaborationController, :perform
    end
  end

  defmacro machine_api do
    quote do
      post "/collaboration/slack/:tenant/:channel_id", ReviewRelayWeb.CollaborationController, :slack
      post "/collaboration/slack/:tenant", ReviewRelayWeb.CollaborationController, :slack_missing_channel
    end
  end
end
