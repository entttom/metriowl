defmodule ReviewRelayWeb.Plugs.ClientIPSession do
  @moduledoc """
  Stores the client IP of the current HTTP request in the session, so LiveViews (whose websocket connect info only
  carries `x-*` headers) use the same address for throttles as controllers.
  """
  import Plug.Conn

  def init(opts), do: opts

  def call(conn, _opts) do
    case ReviewRelay.Auth.ClientIP.from_conn(conn) do
      nil -> conn
      ip -> if get_session(conn, "client_ip") == ip, do: conn, else: put_session(conn, "client_ip", ip)
    end
  end
end
