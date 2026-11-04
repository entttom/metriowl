defmodule ReviewRelayWeb.Routes.ASO do
  @moduledoc """
  Routes of the ASO area (owner: ui agent). See `ReviewRelayWeb.Routes.Insights` for the macro contract and
  `docs/inventory/sales.md` for the planned pages (`/aso`, `/aso/apps/:id`).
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
