defmodule MetriOwlWeb.Routes.Auth do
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
      live "/login", MetriOwlWeb.AuthLive.Login, :index
      live "/login/verify", MetriOwlWeb.AuthLive.LoginVerify, :index
      live "/server/login", MetriOwlWeb.ServerAuthLive.Login, :index
      live "/server/login/verify", MetriOwlWeb.ServerAuthLive.LoginVerify, :index
      # Consent page of the OAuth server of the MCP endpoint (sends visitors without a session to the sign-in).
      live "/oauth/consent", MetriOwlWeb.AuthLive.OAuthConsent, :index
    end
  end

  defmacro tenant_live do
    quote do
      live "/security", MetriOwlWeb.SecurityLive.Index, :index
    end
  end

  defmacro tenant_admin_live do
    quote do
      live "/users", MetriOwlWeb.UsersLive.Index, :index
      live "/users/:id", MetriOwlWeb.UsersLive.Index, :edit
      live "/settings/api", MetriOwlWeb.SettingsLive.Api, :index
      live "/settings/api/tokens", MetriOwlWeb.SettingsLive.Api, :tokens
      live "/settings/api/webhooks", MetriOwlWeb.SettingsLive.Api, :webhooks
      live "/settings/api/channels", MetriOwlWeb.SettingsLive.Api, :channels
      live "/settings/api/ai", MetriOwlWeb.SettingsLive.Api, :ai
      live "/settings/api/permissions", MetriOwlWeb.SettingsLive.Api, :permissions
      live "/settings/sso", MetriOwlWeb.SettingsLive.Sso, :index
      live "/activity", MetriOwlWeb.ActivityLive.Index, :index
    end
  end

  defmacro server_live do
    quote do
      live "/server/security", MetriOwlWeb.ServerLive.Security, :index
    end
  end

  defmacro browser do
    quote do
      get "/oauth/authorize", MetriOwlWeb.OAuthController, :authorize
      get "/oauth/login", MetriOwlWeb.OAuthController, :login
    end
  end

  defmacro session_api do
    quote do
      post "/auth/login", MetriOwlWeb.SessionController, :create
      post "/auth/login/verify", MetriOwlWeb.SessionController, :verify_mfa
      post "/auth/logout", MetriOwlWeb.SessionController, :delete
      post "/auth/server/login", MetriOwlWeb.SessionController, :create_server
      post "/auth/server/login/verify", MetriOwlWeb.SessionController, :verify_server_mfa

      get "/auth/oidc/start", MetriOwlWeb.OidcController, :start
      get "/auth/oidc/callback", MetriOwlWeb.OidcController, :callback

      post "/auth/passkey/options", MetriOwlWeb.PasskeyController, :login_options
      post "/auth/passkey/verify", MetriOwlWeb.PasskeyController, :login_verify
      post "/auth/server-passkey/options", MetriOwlWeb.ServerPasskeyController, :login_options
      post "/auth/server-passkey/verify", MetriOwlWeb.ServerPasskeyController, :login_verify

      post "/security/password", MetriOwlWeb.SecurityController, :password
      post "/security/sessions", MetriOwlWeb.SecurityController, :sessions
      post "/security/totp", MetriOwlWeb.SecurityController, :totp
      post "/security/passkeys/register/options", MetriOwlWeb.PasskeyController, :register_options
      post "/security/passkeys/register/verify", MetriOwlWeb.PasskeyController, :register_verify
      post "/server/security/passkeys/register/options", MetriOwlWeb.ServerPasskeyController, :register_options
      post "/server/security/passkeys/register/verify", MetriOwlWeb.ServerPasskeyController, :register_verify
    end
  end

  defmacro machine_api do
    quote do
      post "/oauth/register", MetriOwlWeb.OAuthController, :register
      post "/oauth/token", MetriOwlWeb.OAuthController, :token
      post "/oauth/revoke", MetriOwlWeb.OAuthController, :revoke
      options "/oauth/:endpoint", MetriOwlWeb.OAuthController, :preflight
    end
  end
end
