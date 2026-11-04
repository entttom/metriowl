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
  @protected_hooks [:require_user, :require_editor, :require_admin, :require_server_admin]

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
      audit_logout(conn)
      Session.revoke(session)
      ReviewRelayWeb.Endpoint.broadcast(Session.live_socket_id(session), "disconnect", %{})
    end

    conn |> configure_session(renew: true) |> clear_session()
  end

  # Security review finding 8: sign-outs of a valid session are audited.
  defp audit_logout(conn) do
    case conn.assigns[:current_actor] do
      %Actor{kind: :user, tenant_id: tenant_id, user_id: user_id} = actor when is_binary(tenant_id) ->
        ReviewRelay.Audit.log(tenant_id, "user.logout", entity_type: "user", entity_id: user_id, actor: actor)

      %Actor{kind: :server_admin, server_admin_id: admin_id} ->
        ReviewRelay.ControlAudit.log("server_admin.logout", server_admin_id: admin_id)

      _ ->
        :ok
    end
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

    case check(hook, socket.assigns.current_actor) do
      :cont when hook in @protected_hooks -> {:cont, watch_access(socket, hook)}
      :cont -> {:cont, socket}
      {:redirect, path} -> {:halt, Phoenix.LiveView.redirect(socket, to: path)}
    end
  end

  defp check(:mount_current, _), do: :cont
  defp check(:require_user, %Actor{kind: :user}), do: :cont
  defp check(:require_editor, %Actor{kind: :user, role: role}) when role in ["admin", "editor"], do: :cont
  defp check(:require_admin, %Actor{kind: :user, role: "admin"}), do: :cont
  defp check(:require_server_admin, %Actor{kind: :server_admin}), do: :cont
  defp check(:redirect_if_authenticated, %Actor{kind: :user}), do: {:redirect, "/"}
  defp check(:redirect_if_authenticated, %Actor{kind: :server_admin}), do: {:redirect, "/server/tenants"}
  defp check(:redirect_if_authenticated, _), do: :cont
  defp check(:require_server_admin, _), do: {:redirect, "/server/login"}
  defp check(hook, %Actor{kind: :user}) when hook in [:require_editor, :require_admin], do: {:redirect, "/"}
  defp check(_, _), do: {:redirect, "/login"}

  # Security review finding 1: an open LiveView must not keep a role, app access or tenant it lost after mount.
  # * every event re-validates the session (version digest, revocation, enabled user and tenant) and refreshes the
  #   actor (role, app access) before the view handles it;
  # * `:access_changed` on the account topic (sent by `ReviewRelay.Auth.Users.update/3`) reloads the page;
  # * disabling the tenant (`ReviewRelay.Tenants.set_enabled/3`) ends its open views at once.
  defp watch_access(socket, hook) do
    if Phoenix.LiveView.connected?(socket) do
      case socket.assigns.current_actor do
        %Actor{kind: :user, tenant_id: tenant_id} -> ReviewRelay.Tenants.subscribe_status(tenant_id)
        _ -> :ok
      end
    end

    socket
    |> Phoenix.LiveView.attach_hook(:rr_reverify, :handle_event, fn _event, _params, socket ->
      reverify(socket, hook)
    end)
    |> Phoenix.LiveView.attach_hook(:rr_reverify_params, :handle_params, fn _params, uri, socket ->
      reverify_params(socket, hook, uri)
    end)
    |> Phoenix.LiveView.attach_hook(:rr_access, :handle_info, fn
      :access_changed, socket ->
        {:halt, Phoenix.LiveView.redirect(socket, to: socket.assigns[:current_path] || "/")}

      {:tenant_changed, tenant_id, false}, %{assigns: %{current_actor: %Actor{tenant_id: tenant_id}}} = socket ->
        {:halt, Phoenix.LiveView.redirect(socket, to: "/login")}

      _message, socket ->
        {:cont, socket}
    end)
  end

  # URL patches (`<.link patch>`, `push_patch`) reach `handle_params/3` without a `handle_event`. Views that keep the
  # actor, the visible apps or `financial?` in assigns would otherwise serve a patch with the access they had at mount
  # (QA finding: revoked financial grant / app access still returned money and apps). The first call of a view is the
  # mount itself, which resolved the session just before. Later calls refresh the actor; when role, app scope or
  # financial visibility changed, the page is reloaded so every mount-time assign is rebuilt.
  @doc false
  def reverify_params(socket, hook, uri) do
    if socket.assigns[:rr_params_seen] do
      before = socket.assigns[:current_actor]

      case reverify(socket, hook) do
        {:cont, fresh} ->
          if same_access?(before, fresh.assigns[:current_actor]),
            do: {:cont, fresh},
            else: {:halt, Phoenix.LiveView.redirect(fresh, to: local_path(uri))}

        halted ->
          halted
      end
    else
      {:cont, Phoenix.Component.assign(socket, :rr_params_seen, true)}
    end
  end

  defp same_access?(%Actor{} = a, %Actor{} = b) do
    access_key(a) == access_key(b)
  end

  defp same_access?(_, _), do: false

  defp access_key(%Actor{} = actor) do
    app_ids = if is_list(actor.app_ids), do: Enum.sort(actor.app_ids), else: actor.app_ids
    {actor.kind, actor.tenant_id, actor.user_id, actor.role, app_ids, actor.financial?}
  end

  defp local_path(uri) do
    case URI.parse(uri) do
      %URI{path: "/" <> _ = path, query: query} ->
        if String.starts_with?(path, "//"), do: "/", else: if(query, do: path <> "?" <> query, else: path)

      _ ->
        "/"
    end
  end

  @doc false
  def reverify(socket, hook) do
    login = if hook == :require_server_admin, do: "/server/login", else: "/login"

    with {:ok, assigns} <- resolve(socket.assigns[:rr_session], nil),
         :cont <- check(hook, Keyword.fetch!(assigns, :current_actor)) do
      {:cont, Phoenix.Component.assign(socket, assigns)}
    else
      {:redirect, path} -> {:halt, Phoenix.LiveView.redirect(socket, to: path)}
      :error -> {:halt, Phoenix.LiveView.redirect(socket, to: login)}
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
