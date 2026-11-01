defmodule ReviewRelayWeb.Routes.Demo do
  @moduledoc """
  Routes of the public demo (demo mode only, `ReviewRelay.DemoMode`; outside demo mode `/demo` redirects to the
  login page and the endpoints answer 404). Same macro contract as the area route files.

    * `/demo` – start page (`ReviewRelayWeb.DemoLive.Start`)
    * `/server/demo-stats` – visitor statistics (`ReviewRelayWeb.DemoLive.Stats`)
    * `POST /api/demo/{start,switch,reset}` – `ReviewRelayWeb.DemoController`
  """

  defmacro public_live do
    quote do
      live "/demo", ReviewRelayWeb.DemoLive.Start, :index
    end
  end

  defmacro tenant_live, do: quote(do: nil)
  defmacro tenant_admin_live, do: quote(do: nil)

  defmacro server_live do
    quote do
      live "/server/demo-stats", ReviewRelayWeb.DemoLive.Stats, :index
    end
  end

  defmacro browser, do: quote(do: nil)

  defmacro session_api do
    quote do
      post "/demo/start", ReviewRelayWeb.DemoController, :start
      post "/demo/switch", ReviewRelayWeb.DemoController, :switch
      post "/demo/reset", ReviewRelayWeb.DemoController, :reset
    end
  end

  defmacro machine_api, do: quote(do: nil)
end
