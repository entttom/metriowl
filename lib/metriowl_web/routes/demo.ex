defmodule MetriOwlWeb.Routes.Demo do
  @moduledoc """
  Routes of the public demo (demo mode only, `MetriOwl.DemoMode`; outside demo mode `/demo` redirects to the
  login page and the endpoints answer 404). Same macro contract as the area route files.

    * `/demo` – start page (`MetriOwlWeb.DemoLive.Start`)
    * `/server/demo-stats` – visitor statistics (`MetriOwlWeb.DemoLive.Stats`)
    * `POST /api/demo/{start,switch,reset}` – `MetriOwlWeb.DemoController`
  """

  defmacro public_live do
    quote do
      live "/demo", MetriOwlWeb.DemoLive.Start, :index
    end
  end

  defmacro tenant_live, do: quote(do: nil)
  defmacro tenant_admin_live, do: quote(do: nil)

  defmacro server_live do
    quote do
      live "/server/demo-stats", MetriOwlWeb.DemoLive.Stats, :index
    end
  end

  defmacro browser, do: quote(do: nil)

  defmacro session_api do
    quote do
      post "/demo/start", MetriOwlWeb.DemoController, :start
      post "/demo/switch", MetriOwlWeb.DemoController, :switch
      post "/demo/reset", MetriOwlWeb.DemoController, :reset
    end
  end

  defmacro machine_api, do: quote(do: nil)
end
