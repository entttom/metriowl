defmodule ReviewRelayWeb.SessionController do
  @moduledoc """
  Cookie-setting sign-in endpoints (`src/app/api/auth/{login,login/verify,logout,server/login,server/login/verify}`).
  Forms post here from the login LiveViews; every answer is a 303 with the feedback in the flash.
  """
  use ReviewRelayWeb, :controller

  require Logger
  alias ReviewRelay.Auth.{ClientIP, Login, LoginThrottle, ServerAdmins, Tokens}
  alias ReviewRelayWeb.{AuthCookies, AuthFeedback, ThrottleResponses, UserAuth}

  @login_actions [:create, :verify_mfa, :create_server, :verify_server_mfa]
  plug ReviewRelayWeb.Plugs.BodyLimit, [max: 16_000] when action in @login_actions
  plug :require_setup_done when action in @login_actions

  defp require_setup_done(conn, _opts) do
    if ServerAdmins.setup_required?(),
      do: conn |> AuthFeedback.error("/setup", Login.setup_error()) |> halt(),
      else: conn
  end

  # ------------------------------------------------------------------------------------------- tenant

  def create(conn, params) do
    case Login.tenant(params["email"], params["password"], ClientIP.from_conn(conn)) do
      {:session, tenant_id, user} ->
        conn |> UserAuth.log_in_tenant_user(tenant_id, user.id) |> redirect_after_login("/")

      {:mfa, tenant_id, user} ->
        conn
        |> AuthCookies.put_pending_login(Tokens.tenant_pending_login(tenant_id, user.id))
        |> AuthFeedback.see_other("/login/verify")

      {:error, reason} ->
        login_error(conn, "/login", reason)
    end
  rescue
    error ->
      Logger.error("[web] login failed: #{Exception.message(error)}")
      AuthFeedback.generic(conn, "/login")
  end

  def verify_mfa(conn, params) do
    ip = ClientIP.from_conn(conn)
    ip_state = ReviewRelay.Auth.IpThrottle.status("mfa", ip)
    code = params["mfaCode"] |> to_string() |> String.trim()

    if ip_state.blocked do
      ThrottleResponses.ip_blocked_redirect(conn, "/login/verify", ip_state.retry_after_seconds)
    else
      case Tokens.pending_login(AuthCookies.pending_login(conn)) do
        {:tenant, tenant_id, user_id} ->
          if code == "" or String.length(code) > 128 do
            AuthFeedback.error(conn, "/login/verify", Login.invalid_code_error())
          else
            case Login.tenant_mfa(tenant_id, user_id, code, ip) do
              {:session, user} -> conn |> UserAuth.log_in_tenant_user(tenant_id, user.id) |> redirect_after_login("/")
              {:error, reason} -> mfa_error(conn, "/login/verify", "/login", reason)
            end
          end

        _ ->
          conn |> AuthCookies.clear_pending_login() |> AuthFeedback.error("/login", Login.expired_error())
      end
    end
  rescue
    error ->
      Logger.error("[web] MFA login verification failed: #{Exception.message(error)}")
      AuthFeedback.generic(conn, "/login/verify")
  end

  # ------------------------------------------------------------------------------------------- server

  def create_server(conn, params) do
    case Login.server(params["email"], params["password"], ClientIP.from_conn(conn)) do
      {:session, admin} ->
        conn |> UserAuth.log_in_server_admin(admin.id) |> drop_return_to() |> AuthFeedback.see_other("/server/tenants")

      {:mfa, admin} ->
        conn
        |> AuthCookies.put_pending_login(Tokens.server_pending_login(admin.id))
        |> AuthFeedback.see_other("/server/login/verify")

      {:error, reason} ->
        login_error(conn, "/server/login", reason)
    end
  rescue
    error ->
      Logger.error("[server] login failed: #{Exception.message(error)}")
      AuthFeedback.generic(conn, "/server/login")
  end

  def verify_server_mfa(conn, params) do
    ip = ClientIP.from_conn(conn)
    ip_state = ReviewRelay.Auth.IpThrottle.status("mfa", ip)
    code = params["mfaCode"] |> to_string() |> String.trim()

    if ip_state.blocked do
      ThrottleResponses.ip_blocked_redirect(conn, "/server/login/verify", ip_state.retry_after_seconds)
    else
      case Tokens.pending_login(AuthCookies.pending_login(conn)) do
        {:server, admin_id} ->
          if code == "" or String.length(code) > 128 do
            AuthFeedback.error(conn, "/server/login/verify", Login.invalid_code_error())
          else
            case Login.server_mfa(admin_id, code, ip) do
              {:session, admin} ->
                conn
                |> UserAuth.log_in_server_admin(admin.id)
                |> drop_return_to()
                |> AuthFeedback.see_other("/server/tenants")

              {:error, reason} ->
                mfa_error(conn, "/server/login/verify", "/server/login", reason)
            end
          end

        _ ->
          conn |> AuthCookies.clear_pending_login() |> AuthFeedback.error("/server/login", Login.expired_error())
      end
    end
  rescue
    error ->
      Logger.error("[server] MFA login verification failed: #{Exception.message(error)}")
      AuthFeedback.generic(conn, "/server/login/verify")
  end

  # ------------------------------------------------------------------------------------------- logout

  @doc "Revokes the session server-side (jti), ends live connections and clears the cookie."
  def delete(conn, _params) do
    location =
      case UserAuth.current_session(conn) do
        %{"scope" => "server"} -> "/server/login"
        _ -> "/login"
      end

    conn
    |> UserAuth.log_out()
    |> AuthFeedback.see_other(location)
  end

  # ------------------------------------------------------------------------------------------- helpers

  defp redirect_after_login(conn, default) do
    path = UserAuth.after_login_path(conn, default)
    conn |> drop_return_to() |> AuthFeedback.see_other(path)
  end

  defp drop_return_to(conn), do: delete_session(conn, "return_to")

  defp login_error(conn, path, {:ip_blocked, seconds}), do: ThrottleResponses.ip_blocked_redirect(conn, path, seconds)

  defp login_error(conn, path, {:throttled, seconds}),
    do: AuthFeedback.error(conn, path, Login.throttled_error(), LoginThrottle.retry_detail(seconds))

  defp login_error(conn, path, :missing), do: AuthFeedback.error(conn, path, Login.missing_error())
  defp login_error(conn, path, _), do: AuthFeedback.error(conn, path, Login.invalid_error())

  defp mfa_error(conn, verify_path, _login_path, {:ip_blocked, seconds}),
    do: ThrottleResponses.ip_blocked_redirect(conn, verify_path, seconds)

  defp mfa_error(conn, verify_path, _login_path, {:throttled, seconds}),
    do: AuthFeedback.error(conn, verify_path, Login.mfa_throttled_error(), LoginThrottle.retry_detail(seconds))

  defp mfa_error(conn, verify_path, _login_path, :wrong_code),
    do: AuthFeedback.error(conn, verify_path, Login.wrong_code_error())

  defp mfa_error(conn, _verify_path, login_path, _),
    do: conn |> AuthCookies.clear_pending_login() |> AuthFeedback.error(login_path, Login.invalid_error())
end
