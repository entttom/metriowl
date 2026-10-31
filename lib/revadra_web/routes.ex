defmodule RevadraWeb.Routes do
  @moduledoc "Expands one route kind (`:tenant_live`, `:machine_api` …) of every area into the router."

  @areas [
    RevadraWeb.Routes.Auth,
    RevadraWeb.Routes.Reviews,
    RevadraWeb.Routes.Notifications,
    RevadraWeb.Routes.AI,
    RevadraWeb.Routes.Intelligence,
    RevadraWeb.Routes.Insights,
    RevadraWeb.Routes.Settings,
    RevadraWeb.Routes.Public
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
