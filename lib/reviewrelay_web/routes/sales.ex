defmodule ReviewRelayWeb.Routes.Sales do
  @moduledoc """
  Routes of the Sales area (owner: ui agent). See `ReviewRelayWeb.Routes.Insights` for the macro contract and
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
      live "/sales", ReviewRelayWeb.SalesLive.Overview, :index
      live "/sales/apps/:id", ReviewRelayWeb.SalesLive.App, :show
      live "/sales/insights", ReviewRelayWeb.SalesLive.Insights, :index
      live "/sales/reports", ReviewRelayWeb.SalesLive.Reports, :index
      live "/sales/reports/:id", ReviewRelayWeb.SalesLive.Reports, :show
      live "/sales/payouts", ReviewRelayWeb.SalesLive.Payouts, :index
    end
  end

  defmacro tenant_admin_live do
    quote do
      live "/settings/sales/access", ReviewRelayWeb.SettingsLive.FinancialAccess, :index
      live "/settings/sales/alerts", ReviewRelayWeb.SettingsLive.SalesAlerts, :index
      live "/settings/sales/goals", ReviewRelayWeb.SettingsLive.SalesGoals, :index
    end
  end

  defmacro server_live, do: quote(do: nil)

  defmacro browser do
    quote do
      get "/settings/sales", ReviewRelayWeb.StoresRedirectController, :sales
    end
  end

  defmacro session_api do
    quote do
      get "/sales/export", ReviewRelayWeb.SalesExportController, :export
    end
  end

  defmacro machine_api, do: quote(do: nil)
end
