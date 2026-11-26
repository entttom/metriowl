defmodule MetriOwlWeb.Routes.Reviews do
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
      live "/", MetriOwlWeb.DashboardLive, :index
      live "/reviews", MetriOwlWeb.ReviewsLive.Index, :index
      live "/reviews/inbox-zero", MetriOwlWeb.ReviewsLive.InboxZero, :index
      live "/reviews/views", MetriOwlWeb.ReviewsLive.SavedViews, :index
      live "/reviews/:id", MetriOwlWeb.ReviewsLive.Show, :show
      live "/reviews/:id/quality-gate", MetriOwlWeb.ReviewsLive.QualityGate, :show
      live "/reviews/:id/similar", MetriOwlWeb.ReviewsLive.Similar, :show
      live "/reviews/:id/journey", MetriOwlWeb.ReviewsLive.Journey, :show
      live "/reviews/:id/tools", MetriOwlWeb.ReviewsLive.Tools, :show
      live "/reviews/:id/operations", MetriOwlWeb.ReviewsLive.Operations, :show
      live "/reviews/:id/handoff", MetriOwlWeb.ReviewsLive.Handoff, :show
    end
  end

  defmacro tenant_admin_live do
    quote do
      live "/apps", MetriOwlWeb.AppsLive.Index, :index
      live "/apps/:id", MetriOwlWeb.AppsLive.Index, :edit
      live "/stores", MetriOwlWeb.StoresLive.Index, :index
      live "/stores/new", MetriOwlWeb.StoresLive.Connect, :new
      # Before /stores/:store/:id: sales data that belongs to no account any more.
      live "/stores/sources/:id", MetriOwlWeb.StoresLive.DetachedSource, :show
      live "/stores/:store/:id", MetriOwlWeb.StoresLive.Account, :show
      live "/templates", MetriOwlWeb.TemplatesLive.Index, :index
      # Before /templates/:id (same LiveView; labels have their own subpage).
      live "/templates/labels/:id", MetriOwlWeb.TemplatesLive.Index, :edit_label
      live "/templates/:id", MetriOwlWeb.TemplatesLive.Index, :edit_template
    end
  end

  defmacro server_live, do: quote(do: nil)
  # Former store settings pages, merged into /stores (see `MetriOwlWeb.StoresRedirectController`).
  defmacro browser do
    quote do
      get "/connections", MetriOwlWeb.StoresRedirectController, :apple
      get "/connections/:id", MetriOwlWeb.StoresRedirectController, :apple
      get "/settings/google-play", MetriOwlWeb.StoresRedirectController, :google
      get "/settings/google-play/connections/:id", MetriOwlWeb.StoresRedirectController, :google
      get "/settings/google-play/apps/:id", MetriOwlWeb.StoresRedirectController, :google_app
    end
  end

  defmacro session_api do
    quote do
      post "/offline/sync", MetriOwlWeb.OfflineSyncController, :sync
      get "/reviews/export", MetriOwlWeb.ReviewExportController, :export
      get "/reviews/handoff/attachment/:submission_id", MetriOwlWeb.HandoffAttachmentController, :show
    end
  end

  defmacro machine_api, do: quote(do: nil)
end
