defmodule ReviewRelayWeb.Routes.Reviews do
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
      live "/", ReviewRelayWeb.DashboardLive, :index
      live "/reviews", ReviewRelayWeb.ReviewsLive.Index, :index
      live "/reviews/inbox-zero", ReviewRelayWeb.ReviewsLive.InboxZero, :index
      live "/reviews/views", ReviewRelayWeb.ReviewsLive.SavedViews, :index
      live "/reviews/:id", ReviewRelayWeb.ReviewsLive.Show, :show
      live "/reviews/:id/quality-gate", ReviewRelayWeb.ReviewsLive.QualityGate, :show
      live "/reviews/:id/similar", ReviewRelayWeb.ReviewsLive.Similar, :show
      live "/reviews/:id/journey", ReviewRelayWeb.ReviewsLive.Journey, :show
      live "/reviews/:id/tools", ReviewRelayWeb.ReviewsLive.Tools, :show
      live "/reviews/:id/operations", ReviewRelayWeb.ReviewsLive.Operations, :show
      live "/reviews/:id/handoff", ReviewRelayWeb.ReviewsLive.Handoff, :show
    end
  end

  defmacro tenant_admin_live do
    quote do
      live "/apps", ReviewRelayWeb.AppsLive.Index, :index
      live "/apps/:id", ReviewRelayWeb.AppsLive.Index, :edit
      live "/stores", ReviewRelayWeb.StoresLive.Index, :index
      live "/stores/new", ReviewRelayWeb.StoresLive.Connect, :new
      # Before /stores/:store/:id: sales data that belongs to no account any more.
      live "/stores/sources/:id", ReviewRelayWeb.StoresLive.DetachedSource, :show
      live "/stores/:store/:id", ReviewRelayWeb.StoresLive.Account, :show
      live "/templates", ReviewRelayWeb.TemplatesLive.Index, :index
      # Before /templates/:id (same LiveView; labels have their own subpage).
      live "/templates/labels/:id", ReviewRelayWeb.TemplatesLive.Index, :edit_label
      live "/templates/:id", ReviewRelayWeb.TemplatesLive.Index, :edit_template
    end
  end

  defmacro server_live, do: quote(do: nil)
  # Former store settings pages, merged into /stores (see `ReviewRelayWeb.StoresRedirectController`).
  defmacro browser do
    quote do
      get "/connections", ReviewRelayWeb.StoresRedirectController, :apple
      get "/connections/:id", ReviewRelayWeb.StoresRedirectController, :apple
      get "/settings/google-play", ReviewRelayWeb.StoresRedirectController, :google
      get "/settings/google-play/connections/:id", ReviewRelayWeb.StoresRedirectController, :google
      get "/settings/google-play/apps/:id", ReviewRelayWeb.StoresRedirectController, :google_app
    end
  end

  defmacro session_api do
    quote do
      post "/offline/sync", ReviewRelayWeb.OfflineSyncController, :sync
      get "/reviews/export", ReviewRelayWeb.ReviewExportController, :export
      get "/reviews/handoff/attachment/:submission_id", ReviewRelayWeb.HandoffAttachmentController, :show
    end
  end

  defmacro machine_api, do: quote(do: nil)
end
