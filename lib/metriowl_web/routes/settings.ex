defmodule MetriOwlWeb.Routes.Settings do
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
      live "/setup", MetriOwlWeb.SetupLive
    end
  end

  defmacro tenant_live do
    quote do
      live "/mobile", MetriOwlWeb.SettingsLive.MobileConnect
    end
  end

  defmacro tenant_admin_live do
    quote do
      live "/settings", MetriOwlWeb.SettingsLive.Index
      live "/settings/backups", MetriOwlWeb.SettingsLive.Backups, :index
      live "/settings/backups/external", MetriOwlWeb.SettingsLive.Backups, :external
      live "/settings/backups/restore-check", MetriOwlWeb.SettingsLive.Backups, :restore_check
      live "/settings/support", MetriOwlWeb.SettingsLive.Support, :index
      live "/settings/support/integrations", MetriOwlWeb.SettingsLive.Support, :integrations
      live "/settings/support/issues", MetriOwlWeb.SettingsLive.Support, :issues
      live "/settings/support/telemetry", MetriOwlWeb.SettingsLive.Support, :telemetry
      live "/settings/support/status", MetriOwlWeb.SettingsLive.Support, :status
      live "/settings/support/integrations/:id", MetriOwlWeb.SettingsLive.Support, :edit
      live "/settings/support/issues/:id", MetriOwlWeb.SettingsLive.Support, :issue
      live "/settings/support/telemetry/:id", MetriOwlWeb.SettingsLive.Support, :telemetry_source
      live "/settings/support/status/:id", MetriOwlWeb.SettingsLive.Support, :status_source
      live "/github", MetriOwlWeb.SettingsLive.Github
      live "/debug", MetriOwlWeb.SettingsLive.Debug
      live "/onboarding", MetriOwlWeb.OnboardingLive
    end
  end

  defmacro server_live do
    quote do
      live "/server/tenants", MetriOwlWeb.ServerLive.Tenants
      live "/runtime", MetriOwlWeb.ServerLive.Runtime
    end
  end

  defmacro browser do
    quote do
      post "/setup", MetriOwlWeb.SetupController, :create
    end
  end

  defmacro session_api do
    quote do
      post "/backup/database", MetriOwlWeb.BackupController, :download
      post "/server/recovery/export", MetriOwlWeb.ServerRecoveryController, :export
      get "/github-app/register", MetriOwlWeb.GithubAppController, :register
      get "/github-app/manifest/callback", MetriOwlWeb.GithubAppController, :callback
      get "/github-app/oauth/start", MetriOwlWeb.GithubUserOAuthController, :start
      get "/github-app/oauth/callback", MetriOwlWeb.GithubUserOAuthController, :callback
    end
  end

  defmacro machine_api do
    quote do
      post "/github-app/webhook/:tenant_id", MetriOwlWeb.GithubWebhookController, :receive
    end
  end
end
