defmodule MetriOwlWeb.PushRelayEndpoint do
  @moduledoc """
  HTTP endpoint of the push relay (`METRIOWL_ROLE=push_relay`). Started only in that operating mode
  (`MetriOwl.Application.children/1`) instead of `MetriOwlWeb.Endpoint`, so a relay serves nothing but the relay
  routes of `MetriOwlWeb.PushRelayRouter`: no static files, no LiveView socket, no sessions, no instance pages or API.

  There is deliberately no `Plug.Telemetry` and no `Plug.Parsers`: Phoenix would log the request path (which
  contains the address), and the controller reads the body itself with tight limits.
  """
  use Phoenix.Endpoint, otp_app: :metriowl

  plug Plug.RequestId
  plug MetriOwlWeb.PushRelayRouter
end
