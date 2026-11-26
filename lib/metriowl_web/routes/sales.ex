defmodule MetriOwlWeb.Routes.Sales do
  @moduledoc """
  Routes of the Sales area (owner: ui agent). See `MetriOwlWeb.Routes.Insights` for the macro contract and
  `docs/inventory/sales.md` for the pages:

    * `/sales`, `/sales/apps/:id`, `/sales/insights`, `/sales/reports` (+ `/:id`), `/sales/payouts` – any signed-in user
      (data is filtered by app access; money only for financial actors)
    * `/settings/sales/access` (financial access), `/settings/sales/alerts`, `/settings/sales/goals` (earnings goal and
      target currency) – tenant admins; `/settings/sales` (the
      former sales data settings) redirects to `/stores`: the sales data of an account is set up on its store page
    * `GET /api/sales/export` – CSV (session API, audited as `sales.exported`)
  """

  defmacro public_live, do: quote(do: nil)

  defmacro tenant_live do
    quote do
      live "/sales", MetriOwlWeb.SalesLive.Overview, :index
      live "/sales/apps/:id", MetriOwlWeb.SalesLive.App, :show
      live "/sales/insights", MetriOwlWeb.SalesLive.Insights, :index
      live "/sales/reports", MetriOwlWeb.SalesLive.Reports, :index
      live "/sales/reports/:id", MetriOwlWeb.SalesLive.Reports, :show
      live "/sales/payouts", MetriOwlWeb.SalesLive.Payouts, :index
    end
  end

  defmacro tenant_admin_live do
    quote do
      live "/settings/sales/access", MetriOwlWeb.SettingsLive.FinancialAccess, :index
      live "/settings/sales/alerts", MetriOwlWeb.SettingsLive.SalesAlerts, :index
      live "/settings/sales/goals", MetriOwlWeb.SettingsLive.SalesGoals, :index
    end
  end

  defmacro server_live, do: quote(do: nil)

  defmacro browser do
    quote do
      get "/settings/sales", MetriOwlWeb.StoresRedirectController, :sales
    end
  end

  defmacro session_api do
    quote do
      get "/sales/export", MetriOwlWeb.SalesExportController, :export
    end
  end

  defmacro machine_api, do: quote(do: nil)
end
