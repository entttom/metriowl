defmodule ReviewRelayWeb.AuthLive.Redirects do
  @moduledoc false

  @doc "Where an already signed-in visitor of a sign-in page belongs (nil when nobody is signed in)."
  def signed_in_target(socket) do
    cond do
      ReviewRelay.Auth.ServerAdmins.setup_required?() -> "/setup"
      match?(%ReviewRelay.Actor{kind: :user}, socket.assigns[:current_actor]) -> "/"
      match?(%ReviewRelay.Actor{kind: :server_admin}, socket.assigns[:current_actor]) -> "/server/tenants"
      true -> nil
    end
  end
end
