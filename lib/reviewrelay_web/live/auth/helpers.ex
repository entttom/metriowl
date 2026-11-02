defmodule ReviewRelayWeb.AuthLive.NotFoundError do
  @moduledoc "Raised when an Auth subpage names an entry that is missing or belongs to another tenant (renders 404)."
  defexception message: "not found", plug_status: 404
end

defmodule ReviewRelayWeb.AuthLive.Helpers do
  @moduledoc "Small helpers shared by the Auth LiveViews."

  import Phoenix.LiveView, only: [connected?: 1, get_connect_info: 2, put_flash: 3]

  alias ReviewRelay.UserError

  @doc """
  Client IP for throttles: the address seen by the last HTTP request of this session (stored by
  `ReviewRelayWeb.Plugs.ClientIPSession`, honours REVIEWRELAY_CLIENT_IP_HEADER), else the websocket connect info.
  """
  def client_ip(%{assigns: %{session_client_ip: ip}}) when is_binary(ip), do: ip

  def client_ip(socket) do
    if connected?(socket) do
      headers = get_connect_info(socket, :x_headers) || []

      peer =
        case get_connect_info(socket, :peer_data) do
          %{address: address} -> address |> :inet.ntoa() |> to_string()
          _ -> nil
        end

      ReviewRelay.Auth.ClientIP.from_headers(headers, peer)
    end
  rescue
    _ -> nil
  end

  @doc "Flash with a German/English message and optional detail."
  def flash(socket, kind, message, detail \\ nil) do
    locale = socket.assigns[:locale] || "de"
    put_flash(socket, kind, %{message: text(message, locale), detail: text(detail, locale)})
  end

  def text(nil, _locale), do: nil
  def text(value, _locale) when is_binary(value), do: value
  def text(%UserError{} = error, locale), do: UserError.localized(error, locale)

  @doc "Bilingual text from a German/English pair."
  def t(locale, de, en), do: ReviewRelayWeb.I18n.tr(locale, de, en)
end
