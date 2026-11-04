defmodule ReviewRelayWeb.Routes.Sales do
  @moduledoc """
  Routes of the Sales area (owner: ui agent). See `ReviewRelayWeb.Routes.Insights` for the macro contract and
  `docs/inventory/sales.md` for the planned pages (`/sales`, `/sales/apps/:id`, `/sales/insights`, `/sales/reports`,
  `/sales/payouts`, `/settings/sales`, `/settings/sales/alerts`, `GET /api/sales/export`).
  """

  defmacro public_live, do: quote(do: nil)
  defmacro tenant_live, do: quote(do: nil)
  defmacro tenant_admin_live, do: quote(do: nil)
  defmacro server_live, do: quote(do: nil)

  defmacro browser do
    quote do
    end
  end

  defmacro session_api, do: quote(do: nil)
  defmacro machine_api, do: quote(do: nil)
end
