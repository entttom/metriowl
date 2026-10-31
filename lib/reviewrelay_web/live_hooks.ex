defmodule ReviewRelayWeb.LiveHooks do
  @moduledoc """
  Common LiveView hooks: tracks `current_path` for navigation highlighting, handles session revocation
  ("sign out everywhere" ends open LiveViews of the account) and keeps the navigation badges live.

  Signed-in tenant users are subscribed to their notification topic (`ReviewRelay.Notifications.Inbox.subscribe/2`);
  on `:notifications_changed` the assign `nav_counts` (`ReviewRelayWeb.NavData.counts/1`, rendered by the layouts'
  navigation) is recomputed. The message is consumed here unless the view opted in with
  `forward_notifications_changed/1` (e.g. the inbox, which reloads its list as well).
  """
  import Phoenix.Component
  import Phoenix.LiveView

  def on_mount(:default, _params, session, socket) do
    socket =
      socket
      |> assign_new(:current_path, fn -> "/" end)
      |> assign(:session_client_ip, session["client_ip"])
      |> assign_nav_counts()
      |> attach_hook(:rr_current_path, :handle_params, fn _params, url, socket ->
        {:cont, assign(socket, :current_path, URI.parse(url).path || "/")}
      end)
      |> attach_hook(:rr_revocation, :handle_info, fn
        :sessions_revoked, socket ->
          {:halt, redirect(socket, to: login_path(socket))}

        :notifications_changed, socket ->
          socket = assign(socket, :nav_counts, ReviewRelayWeb.NavData.counts(socket.assigns.current_actor))
          if socket.assigns[:forward_notifications_changed], do: {:cont, socket}, else: {:halt, socket}

        _other, socket ->
          {:cont, socket}
      end)

    {:cont, socket}
  end

  @doc "Lets `:notifications_changed` reach the view's own `handle_info/2` after the badge update."
  def forward_notifications_changed(socket), do: assign(socket, :forward_notifications_changed, true)

  defp assign_nav_counts(socket) do
    case socket.assigns[:current_actor] do
      %ReviewRelay.Actor{kind: :user, tenant_id: tenant_id, user_id: user_id} = actor
      when is_binary(tenant_id) and is_binary(user_id) ->
        if connected?(socket), do: ReviewRelay.Notifications.Inbox.subscribe(tenant_id, user_id)
        assign(socket, :nav_counts, ReviewRelayWeb.NavData.counts(actor))

      _ ->
        assign(socket, :nav_counts, nil)
    end
  end

  defp login_path(%{assigns: %{current_actor: %ReviewRelay.Actor{kind: :server_admin}}}), do: "/server/login"
  defp login_path(_socket), do: "/login"
end
