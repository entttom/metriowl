defmodule RevadraWeb.Routes.Auth do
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
      live "/login", RevadraWeb.AuthLive.Login, :index
      live "/login/verify", RevadraWeb.AuthLive.LoginVerify, :index
      live "/server/login", RevadraWeb.ServerAuthLive.Login, :index
      live "/server/login/verify", RevadraWeb.ServerAuthLive.LoginVerify, :index
    end
  end

  defmacro tenant_live do
    quote do
      live "/security", RevadraWeb.SecurityLive.Index, :index
    end
  end

  defmacro tenant_admin_live do
    quote do
      live "/users", RevadraWeb.UsersLive.Index, :index
      live "/settings/api", RevadraWeb.SettingsLive.Api, :index
      live "/settings/sso", RevadraWeb.SettingsLive.Sso, :index
      live "/activity", RevadraWeb.ActivityLive.Index, :index
    end
  end

  defmacro server_live do
    quote do
      live "/server/security", RevadraWeb.ServerLive.Security, :index
    end
  end

  defmacro browser, do: quote(do: nil)

  defmacro session_api do
    quote do
      post "/auth/login", RevadraWeb.SessionController, :create
      post "/auth/login/verify", RevadraWeb.SessionController, :verify_mfa
      post "/auth/logout", RevadraWeb.SessionController, :delete
      post "/auth/server/login", RevadraWeb.SessionController, :create_server
      post "/auth/server/login/verify", RevadraWeb.SessionController, :verify_server_mfa

      get "/auth/oidc/start", RevadraWeb.OidcController, :start
      get "/auth/oidc/callback", RevadraWeb.OidcController, :callback

      post "/auth/passkey/options", RevadraWeb.PasskeyController, :login_options
      post "/auth/passkey/verify", RevadraWeb.PasskeyController, :login_verify
      post "/auth/server-passkey/options", RevadraWeb.ServerPasskeyController, :login_options
      post "/auth/server-passkey/verify", RevadraWeb.ServerPasskeyController, :login_verify

      post "/security/password", RevadraWeb.SecurityController, :password
      post "/security/sessions", RevadraWeb.SecurityController, :sessions
      post "/security/totp", RevadraWeb.SecurityController, :totp
      post "/security/passkeys/register/options", RevadraWeb.PasskeyController, :register_options
      post "/security/passkeys/register/verify", RevadraWeb.PasskeyController, :register_verify
      post "/server/security/passkeys/register/options", RevadraWeb.ServerPasskeyController, :register_options
      post "/server/security/passkeys/register/verify", RevadraWeb.ServerPasskeyController, :register_verify
    end
  end

  defmacro machine_api, do: quote(do: nil)
end
