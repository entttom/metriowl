defmodule ReviewRelayWeb.Routes.Settings do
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
      live "/setup", ReviewRelayWeb.SetupLive
    end
  end

  defmacro tenant_live, do: quote(do: nil)

  defmacro tenant_admin_live do
    quote do
      live "/settings", ReviewRelayWeb.SettingsLive.Index
      live "/settings/backups", ReviewRelayWeb.SettingsLive.Backups, :index
      live "/settings/backups/external", ReviewRelayWeb.SettingsLive.Backups, :external
      live "/settings/backups/restore-check", ReviewRelayWeb.SettingsLive.Backups, :restore_check
      live "/settings/support", ReviewRelayWeb.SettingsLive.Support, :index
      live "/settings/support/integrations", ReviewRelayWeb.SettingsLive.Support, :integrations
      live "/settings/support/issues", ReviewRelayWeb.SettingsLive.Support, :issues
      live "/settings/support/telemetry", ReviewRelayWeb.SettingsLive.Support, :telemetry
      live "/settings/support/status", ReviewRelayWeb.SettingsLive.Support, :status
      live "/settings/support/integrations/:id", ReviewRelayWeb.SettingsLive.Support, :edit
      live "/settings/support/issues/:id", ReviewRelayWeb.SettingsLive.Support, :issue
      live "/settings/support/telemetry/:id", ReviewRelayWeb.SettingsLive.Support, :telemetry_source
      live "/settings/support/status/:id", ReviewRelayWeb.SettingsLive.Support, :status_source
      live "/github", ReviewRelayWeb.SettingsLive.Github
      live "/debug", ReviewRelayWeb.SettingsLive.Debug
      live "/onboarding", ReviewRelayWeb.OnboardingLive
    end
  end

  defmacro server_live do
    quote do
      live "/server/tenants", ReviewRelayWeb.ServerLive.Tenants
      live "/runtime", ReviewRelayWeb.ServerLive.Runtime
    end
  end

  defmacro browser do
    quote do
      post "/setup", ReviewRelayWeb.SetupController, :create
    end
  end

  defmacro session_api do
    quote do
      post "/backup/database", ReviewRelayWeb.BackupController, :download
      post "/server/recovery/export", ReviewRelayWeb.ServerRecoveryController, :export
      get "/github-app/register", ReviewRelayWeb.GithubAppController, :register
      get "/github-app/manifest/callback", ReviewRelayWeb.GithubAppController, :callback
    end
  end

  defmacro machine_api, do: quote(do: nil)
end
