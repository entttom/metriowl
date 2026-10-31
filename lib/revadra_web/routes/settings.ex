defmodule RevadraWeb.Routes.Settings do
  @moduledoc """
  Routes of the Settings area. The router expands these macros inside fixed scopes and live sessions, so every area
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
      live "/setup", RevadraWeb.SetupLive
    end
  end

  defmacro tenant_live, do: quote(do: nil)

  defmacro tenant_admin_live do
    quote do
      live "/settings", RevadraWeb.SettingsLive.Index
      live "/settings/backups", RevadraWeb.SettingsLive.Backups
      live "/settings/support", RevadraWeb.SettingsLive.Support
      live "/github", RevadraWeb.SettingsLive.Github
      live "/debug", RevadraWeb.SettingsLive.Debug
      live "/onboarding", RevadraWeb.OnboardingLive
    end
  end

  defmacro server_live do
    quote do
      live "/server/tenants", RevadraWeb.ServerLive.Tenants
      live "/runtime", RevadraWeb.ServerLive.Runtime
    end
  end

  defmacro browser do
    quote do
      post "/setup", RevadraWeb.SetupController, :create
    end
  end

  defmacro session_api do
    quote do
      get "/backup/database", RevadraWeb.BackupController, :download
      post "/backup/database", RevadraWeb.BackupController, :download
      post "/server/recovery/export", RevadraWeb.ServerRecoveryController, :export
      get "/github-app/register", RevadraWeb.GithubAppController, :register
      get "/github-app/manifest/callback", RevadraWeb.GithubAppController, :callback
    end
  end

  defmacro machine_api, do: quote(do: nil)
end
