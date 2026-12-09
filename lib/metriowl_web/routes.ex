defmodule MetriOwlWeb.Routes do
  @moduledoc "Expands one route kind (`:tenant_live`, `:machine_api` …) of every area into the router."

  @areas [
    MetriOwlWeb.Routes.Auth,
    MetriOwlWeb.Routes.Reviews,
    MetriOwlWeb.Routes.Notifications,
    MetriOwlWeb.Routes.AI,
    MetriOwlWeb.Routes.Intelligence,
    MetriOwlWeb.Routes.Insights,
    MetriOwlWeb.Routes.Sales,
    MetriOwlWeb.Routes.ASO,
    MetriOwlWeb.Routes.ProductAnalytics,
    MetriOwlWeb.Routes.Support,
    MetriOwlWeb.Routes.Settings,
    MetriOwlWeb.Routes.Public,
    MetriOwlWeb.Routes.Demo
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
