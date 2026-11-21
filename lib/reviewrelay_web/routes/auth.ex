defmodule ReviewRelayWeb.Routes.Auth do
  @moduledoc """
  Routes of the Auth area. The router expands these macros inside fixed scopes and live sessions, so every area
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
      live "/login", ReviewRelayWeb.AuthLive.Login, :index
      live "/login/verify", ReviewRelayWeb.AuthLive.LoginVerify, :index
      live "/server/login", ReviewRelayWeb.ServerAuthLive.Login, :index
      live "/server/login/verify", ReviewRelayWeb.ServerAuthLive.LoginVerify, :index
      # Consent page of the OAuth server of the MCP endpoint (sends visitors without a session to the sign-in).
      live "/oauth/consent", ReviewRelayWeb.AuthLive.OAuthConsent, :index
    end
  end

  defmacro tenant_live do
    quote do
      live "/security", ReviewRelayWeb.SecurityLive.Index, :index
    end
  end

  defmacro tenant_admin_live do
    quote do
      live "/users", ReviewRelayWeb.UsersLive.Index, :index
      live "/users/:id", ReviewRelayWeb.UsersLive.Index, :edit
      live "/settings/api", ReviewRelayWeb.SettingsLive.Api, :index
      live "/settings/api/tokens", ReviewRelayWeb.SettingsLive.Api, :tokens
      live "/settings/api/webhooks", ReviewRelayWeb.SettingsLive.Api, :webhooks
      live "/settings/api/channels", ReviewRelayWeb.SettingsLive.Api, :channels
      live "/settings/api/ai", ReviewRelayWeb.SettingsLive.Api, :ai
      live "/settings/sso", ReviewRelayWeb.SettingsLive.Sso, :index
      live "/activity", ReviewRelayWeb.ActivityLive.Index, :index
    end
  end

  defmacro server_live do
    quote do
      live "/server/security", ReviewRelayWeb.ServerLive.Security, :index
    end
  end

  defmacro browser do
    quote do
      get "/oauth/authorize", ReviewRelayWeb.OAuthController, :authorize
      get "/oauth/login", ReviewRelayWeb.OAuthController, :login
    end
  end

  defmacro session_api do
    quote do
      post "/auth/login", ReviewRelayWeb.SessionController, :create
      post "/auth/login/verify", ReviewRelayWeb.SessionController, :verify_mfa
      post "/auth/logout", ReviewRelayWeb.SessionController, :delete
      post "/auth/server/login", ReviewRelayWeb.SessionController, :create_server
      post "/auth/server/login/verify", ReviewRelayWeb.SessionController, :verify_server_mfa

      get "/auth/oidc/start", ReviewRelayWeb.OidcController, :start
      get "/auth/oidc/callback", ReviewRelayWeb.OidcController, :callback

      post "/auth/passkey/options", ReviewRelayWeb.PasskeyController, :login_options
      post "/auth/passkey/verify", ReviewRelayWeb.PasskeyController, :login_verify
      post "/auth/server-passkey/options", ReviewRelayWeb.ServerPasskeyController, :login_options
      post "/auth/server-passkey/verify", ReviewRelayWeb.ServerPasskeyController, :login_verify

      post "/security/password", ReviewRelayWeb.SecurityController, :password
      post "/security/sessions", ReviewRelayWeb.SecurityController, :sessions
      post "/security/totp", ReviewRelayWeb.SecurityController, :totp
      post "/security/passkeys/register/options", ReviewRelayWeb.PasskeyController, :register_options
      post "/security/passkeys/register/verify", ReviewRelayWeb.PasskeyController, :register_verify
      post "/server/security/passkeys/register/options", ReviewRelayWeb.ServerPasskeyController, :register_options
      post "/server/security/passkeys/register/verify", ReviewRelayWeb.ServerPasskeyController, :register_verify
    end
  end

  defmacro machine_api do
    quote do
      post "/oauth/register", ReviewRelayWeb.OAuthController, :register
      post "/oauth/token", ReviewRelayWeb.OAuthController, :token
      post "/oauth/revoke", ReviewRelayWeb.OAuthController, :revoke
      options "/oauth/:endpoint", ReviewRelayWeb.OAuthController, :preflight
    end
  end
end
