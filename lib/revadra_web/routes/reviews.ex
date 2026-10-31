defmodule RevadraWeb.Routes.Reviews do
  @moduledoc """
  Routes of the Reviews area. The router expands these macros inside fixed scopes and live sessions, so every area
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
      live "/", RevadraWeb.DashboardLive, :index
      live "/reviews", RevadraWeb.ReviewsLive.Index, :index
      live "/reviews/inbox-zero", RevadraWeb.ReviewsLive.InboxZero, :index
      live "/reviews/views", RevadraWeb.ReviewsLive.SavedViews, :index
      live "/reviews/:id", RevadraWeb.ReviewsLive.Show, :show
      live "/reviews/:id/quality-gate", RevadraWeb.ReviewsLive.QualityGate, :show
      live "/reviews/:id/similar", RevadraWeb.ReviewsLive.Similar, :show
      live "/reviews/:id/journey", RevadraWeb.ReviewsLive.Journey, :show
      live "/reviews/:id/tools", RevadraWeb.ReviewsLive.Tools, :show
      live "/reviews/:id/operations", RevadraWeb.ReviewsLive.Operations, :show
      live "/reviews/:id/handoff", RevadraWeb.ReviewsLive.Handoff, :show
    end
  end

  defmacro tenant_admin_live do
    quote do
      live "/apps", RevadraWeb.AppsLive.Index, :index
      live "/connections", RevadraWeb.ConnectionsLive.Index, :index
      live "/templates", RevadraWeb.TemplatesLive.Index, :index
      live "/settings/google-play", RevadraWeb.SettingsLive.GooglePlay, :index
    end
  end

  defmacro server_live, do: quote(do: nil)
  defmacro browser, do: quote(do: nil)

  defmacro session_api do
    quote do
      post "/offline/sync", RevadraWeb.OfflineSyncController, :sync
      get "/reviews/export", RevadraWeb.ReviewExportController, :export
      get "/reviews/handoff/attachment/:submission_id", RevadraWeb.HandoffAttachmentController, :show
    end
  end

  defmacro machine_api, do: quote(do: nil)
end
