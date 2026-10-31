defmodule RevadraWeb.LiveHooks do
  @moduledoc """
  Common LiveView hooks: tracks `current_path` for navigation highlighting and handles session revocation
  ("sign out everywhere" ends open LiveViews of the account).
  """
  import Phoenix.Component
  import Phoenix.LiveView

  def on_mount(:default, _params, session, socket) do
    socket =
      socket
      |> assign_new(:current_path, fn -> "/" end)
      |> assign(:session_client_ip, session["client_ip"])
      |> attach_hook(:rr_current_path, :handle_params, fn _params, url, socket ->
        {:cont, assign(socket, :current_path, URI.parse(url).path || "/")}
      end)
      |> attach_hook(:rr_revocation, :handle_info, fn
        :sessions_revoked, socket -> {:halt, redirect(socket, to: login_path(socket))}
        _other, socket -> {:cont, socket}
      end)

    {:cont, socket}
  end

  defp login_path(%{assigns: %{current_actor: %Revadra.Actor{kind: :server_admin}}}), do: "/server/login"
  defp login_path(_socket), do: "/login"
end
