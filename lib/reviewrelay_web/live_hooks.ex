defmodule ReviewRelayWeb.LiveHooks do
  @moduledoc """
  Common LiveView hooks: tracks `current_path` for navigation highlighting, handles session revocation
  ("sign out everywhere" ends open LiveViews of the account) and keeps the navigation badges live.

  Signed-in tenant users are subscribed to their notification topic (`ReviewRelay.Notifications.Inbox.subscribe/2`);
  on `:notifications_changed` the assign `nav_counts` (`ReviewRelayWeb.NavData.counts/1`, rendered by the layouts'
  navigation) is recomputed. The message is consumed here unless the view opted in with
  `forward_notifications_changed/1` (e.g. the inbox, which reloads its list as well).

  Demo mode (`ReviewRelay.DemoMode`): inside a visitor's sandbox, page views, LiveView events and the banner's
  `demo:heartbeat` are recorded for the anonymous statistics (`ReviewRelay.DemoMode.Stats`).
  """
  import Phoenix.Component
  import Phoenix.LiveView

  alias ReviewRelay.DemoMode.Stats

  def on_mount(:default, _params, session, socket) do
    socket =
      socket
      |> assign_new(:current_path, fn -> "/" end)
      |> assign(:session_client_ip, session["client_ip"])
      |> assign_nav_counts()
      |> assign_demo_visit()
      |> attach_hook(:rr_current_path, :handle_params, fn _params, url, socket ->
        path = URI.parse(url).path || "/"
        {:cont, socket |> assign(:current_path, path) |> track_demo_page(path)}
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

    socket =
      if socket.assigns.demo_visit_id,
        do: attach_hook(socket, :rr_demo, :handle_event, &demo_event/3),
        else: socket

    {:cont, socket}
  end

  defp assign_demo_visit(socket) do
    visit_id =
      with true <- ReviewRelay.DemoMode.enabled?() and connected?(socket),
           %ReviewRelay.Actor{kind: :user, tenant_id: tenant_id} <- socket.assigns[:current_actor],
           %{id: id} <- ReviewRelay.DemoMode.Sandbox.active_visit(tenant_id) do
        id
      else
        _ -> nil
      end

    assign(socket, demo_visit_id: visit_id, demo_last_path: nil)
  end

  # Patches that keep the path (filters, tabs) are not new page views.
  defp track_demo_page(%{assigns: %{demo_visit_id: id, demo_last_path: last}} = socket, path)
       when is_binary(id) and path != last do
    Stats.page_view(id, path)
    assign(socket, :demo_last_path, path)
  end

  defp track_demo_page(socket, _path), do: socket

  defp demo_event("demo:heartbeat", _params, socket) do
    Stats.heartbeat(socket.assigns.demo_visit_id)
    {:halt, socket}
  end

  defp demo_event(event, params, socket) do
    Stats.action(socket.assigns.demo_visit_id, event, params)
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
