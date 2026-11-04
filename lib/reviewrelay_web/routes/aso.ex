defmodule ReviewRelayWeb.Routes.ASO do
  @moduledoc """
  Routes of the ASO area (owner: ui agent). See `ReviewRelayWeb.Routes.Insights` for the macro contract and
  `docs/inventory/sales.md` for the pages: `/aso` (apps overview) and `/aso/apps/:id` (tabs via `?tab=`).
  """

  defmacro public_live, do: quote(do: nil)

  defmacro tenant_live do
    quote do
      live "/aso", ReviewRelayWeb.AsoLive.Index, :index
      live "/aso/apps/:id", ReviewRelayWeb.AsoLive.App, :show
    end
  end

  defmacro tenant_admin_live, do: quote(do: nil)
  defmacro server_live, do: quote(do: nil)

  defmacro browser do
    quote do
    end
  end

  defmacro session_api, do: quote(do: nil)
  defmacro machine_api, do: quote(do: nil)
end
