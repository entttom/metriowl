defmodule ReviewRelayWeb.Routes do
  @moduledoc "Expands one route kind (`:tenant_live`, `:machine_api` …) of every area into the router."

  @areas [
    ReviewRelayWeb.Routes.Auth,
    ReviewRelayWeb.Routes.Reviews,
    ReviewRelayWeb.Routes.Notifications,
    ReviewRelayWeb.Routes.AI,
    ReviewRelayWeb.Routes.Intelligence,
    ReviewRelayWeb.Routes.Insights,
    ReviewRelayWeb.Routes.Sales,
    ReviewRelayWeb.Routes.ASO,
    ReviewRelayWeb.Routes.ProductAnalytics,
    ReviewRelayWeb.Routes.Settings,
    ReviewRelayWeb.Routes.Public,
    ReviewRelayWeb.Routes.Demo
  ]

  defmacro all(kind) when is_atom(kind) do
    calls =
      for area <- @areas do
        quote do
          require unquote(area)
          unquote(area).unquote(kind)()
        end
      end

    {:__block__, [], calls}
  end
end
