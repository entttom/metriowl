defmodule ReviewRelayWeb.UserAuth do
  @moduledoc """
  Authentication for controllers and LiveViews.

  Assigns: `current_actor` (`%ReviewRelay.Actor{}` or nil), `current_user`, `current_tenant`, `current_server_admin`.

  LiveViews use `on_mount`:

      live_session :tenant, on_mount: [{ReviewRelayWeb.UserAuth, :require_user}] do … end

  Hooks: `:mount_current` (optional), `:require_user`, `:require_editor`, `:require_admin`,
  `:require_server_admin`, `:redirect_if_authenticated`.
  Every hook re-validates the session (version digest, revocation, enabled tenant/user) on mount.
  """
  use ReviewRelayWeb, :verified_routes

  import Plug.Conn
  import Phoenix.Controller

  alias ReviewRelay.Actor
  alias ReviewRelay.Auth.{Access, Session}

  @session_key "rr_session"

  # --------------------------------------------------------------------------------------------- plugs

  @doc "Plug: loads the session into assigns."
  def fetch_current_actor(conn, _opts) do
    case conn |> get_session(@session_key) |> resolve(client_ip(conn)) do
      {:ok, assigns} -> Enum.reduce(assigns, conn, fn {k, v}, c -> assign(c, k, v) end)
      :error -> conn |> clear_invalid_session() |> assign_empty()
    end
  end

  defp assign_empty(conn),
    do:
      conn
      |> assign(:current_actor, nil)
      |> assign(:current_user, nil)
      |> assign(:current_tenant, nil)
      |> assign(:current_server_admin, nil)

  defp clear_invalid_session(conn) do
    if get_session(conn, @session_key), do: delete_session(conn, @session_key), else: conn
  end

  def require_user(conn, _opts) do
    if match?(%Actor{kind: :user}, conn.assigns[:current_actor]),
      do: conn,
      else: deny(conn, "/login")
  end

  def require_admin(conn, _opts) do
    case conn.assigns[:current_actor] do
      %Actor{kind: :user, role: "admin"} -> conn
      %Actor{kind: :user} -> forbidden(conn)
      _ -> deny(conn, "/login")
    end
  end

  def require_server_admin(conn, _opts) do
    if match?(%Actor{kind: :server_admin}, conn.assigns[:current_actor]),
      do: conn,
      else: deny(conn, "/server/login")
  end

  defp deny(conn, path) do
    if json_request?(conn) do
      conn |> put_status(401) |> json(%{error: "Unauthorized"}) |> halt()
    else
      conn |> maybe_store_return_to() |> redirect(to: path) |> halt()
    end
  end

  defp forbidden(conn) do
    if json_request?(conn) do
      conn |> put_status(403) |> json(%{error: "Forbidden"}) |> halt()
    else
      conn |> redirect(to: "/") |> halt()
    end
  end

  defp json_request?(conn), do: String.starts_with?(conn.request_path, "/api/")

  defp maybe_store_return_to(%{method: "GET"} = conn),
    do: put_session(conn, "return_to", ReviewRelayWeb.ReturnTo.safe(current_path(conn)))

  defp maybe_store_return_to(conn), do: conn

  # --------------------------------------------------------------------------------------------- login / logout

  @doc "Starts a tenant session (renews the session id to prevent fixation)."
  def log_in_tenant_user(conn, tenant_id, user_id) do
    session = Session.new_tenant_session(tenant_id, user_id)
    put_new_session(conn, session)
  end

  def log_in_server_admin(conn, server_admin_id) do
    session = Session.new_server_session(server_admin_id)
    put_new_session(conn, session)
  end

  defp put_new_session(conn, session) do
    return_to = get_session(conn, "return_to")
    locale = get_session(conn, "locale")
    theme = get_session(conn, "theme")

    conn
    |> configure_session(renew: true)
    |> clear_session()
    |> put_session(@session_key, session)
    |> put_session(:live_socket_id, Session.live_socket_id(session))
    |> put_session("locale", locale)
    |> put_session("theme", theme)
    |> put_session("return_to", return_to)
  end

  @doc "Re-issues the current session (after a password change or \"sign out other sessions\")."
  def reissue(conn) do
    case get_session(conn, @session_key) do
      %{"scope" => "tenant", "tenant_id" => t, "user_id" => u} -> log_in_tenant_user(conn, t, u)
      %{"scope" => "server", "server_admin_id" => a} -> log_in_server_admin(conn, a)
      _ -> conn
    end
  end

  @doc "Ends the session: revokes the jti, disconnects live sockets and clears the cookie."
  def log_out(conn) do
    session = get_session(conn, @session_key)

    if session do
      Session.revoke(session)
      ReviewRelayWeb.Endpoint.broadcast(Session.live_socket_id(session), "disconnect", %{})
    end

    conn |> configure_session(renew: true) |> clear_session()
  end

  @doc "Path to continue after login (stored return_to or the default)."
  def after_login_path(conn, default) do
    ReviewRelayWeb.ReturnTo.safe(get_session(conn, "return_to"), default)
  end

  def current_session(conn), do: get_session(conn, @session_key)

  # --------------------------------------------------------------------------------------------- LiveView

  def on_mount(hook, _params, session, socket) do
    socket = Phoenix.Component.assign_new(socket, :locale, fn -> session["locale"] || "de" end)
    socket = Phoenix.Component.assign_new(socket, :theme, fn -> session["theme"] || "system" end)
    Gettext.put_locale(ReviewRelayWeb.Gettext, socket.assigns.locale)

    resolved =
      case resolve(session[@session_key], nil) do
        {:ok, assigns} -> assigns
        :error -> [current_actor: nil, current_user: nil, current_tenant: nil, current_server_admin: nil]
      end

    socket = Phoenix.Component.assign(socket, resolved)
    socket = Phoenix.Component.assign(socket, :rr_session, session[@session_key])

    if Phoenix.LiveView.connected?(socket) and session[@session_key] do
      Phoenix.PubSub.subscribe(ReviewRelay.PubSub, "account:" <> Session.account_key(session[@session_key]))
    end

    actor = socket.assigns.current_actor

    case {hook, actor} do
      {:mount_current, _} ->
        {:cont, socket}

      {:require_user, %Actor{kind: :user}} ->
        {:cont, socket}

      {:require_editor, %Actor{kind: :user, role: role}} when role in ["admin", "editor"] ->
        {:cont, socket}

      {:require_admin, %Actor{kind: :user, role: "admin"}} ->
        {:cont, socket}

      {:require_server_admin, %Actor{kind: :server_admin}} ->
        {:cont, socket}

      {:redirect_if_authenticated, %Actor{kind: :user}} ->
        {:halt, Phoenix.LiveView.redirect(socket, to: "/")}

      {:redirect_if_authenticated, %Actor{kind: :server_admin}} ->
        {:halt, Phoenix.LiveView.redirect(socket, to: "/server/tenants")}

      {:redirect_if_authenticated, _} ->
        {:cont, socket}

      {:require_server_admin, _} ->
        {:halt, Phoenix.LiveView.redirect(socket, to: "/server/login")}

      {hook, %Actor{kind: :user}} when hook in [:require_editor, :require_admin] ->
        {:halt, Phoenix.LiveView.redirect(socket, to: "/")}

      {_, _} ->
        {:halt, Phoenix.LiveView.redirect(socket, to: "/login")}
    end
  end

  # --------------------------------------------------------------------------------------------- helpers

  defp resolve(nil, _ip), do: :error

  defp resolve(session, _ip) do
    case Session.verify(session) do
      {:ok, {:tenant, tenant, user}} ->
        actor = Access.actor_for_user(tenant, user, session_jti: session["jti"])

        {:ok, [current_actor: actor, current_user: user, current_tenant: tenant, current_server_admin: nil]}

      {:ok, {:server, admin}} ->
        actor = %Actor{
          kind: :server_admin,
          server_admin_id: admin.id,
          server_admin: admin,
          session_jti: session["jti"]
        }

        {:ok, [current_actor: actor, current_user: nil, current_tenant: nil, current_server_admin: admin]}

      :error ->
        :error
    end
  end

  defp client_ip(conn), do: ReviewRelay.Auth.ClientIP.from_conn(conn)
end
