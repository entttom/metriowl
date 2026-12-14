defmodule MetriOwlWeb.PushRelayRouter do
  @moduledoc """
  Routes of the push relay (`MetriOwlWeb.PushRelayEndpoint`): `GET /health`, `POST /v1/addresses`,
  `POST /v1/push/:address`; everything else is 404. Router logging is off for every route (`log: false`), so neither
  the address nor any parameter reaches a log line.
  """
  use Phoenix.Router, helpers: false

  import Phoenix.Controller

  pipeline :relay do
    plug :put_format, "json"
    plug MetriOwlWeb.Plugs.SecurityHeaders, csp: :baseline
  end

  scope "/", MetriOwlWeb.PushRelay do
    pipe_through :relay

    get "/health", RelayController, :health, log: false
    post "/v1/addresses", RelayController, :create_address, log: false
    post "/v1/push/:address", RelayController, :push, log: false
    match :*, "/*path", RelayController, :not_found, log: false
  end
end
