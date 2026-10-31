defmodule ReviewRelayWeb.SecurityController do
  @moduledoc """
  Security forms that change the session cookie (`src/app/api/security/{password,sessions,totp}/route.ts`), posted
  from `/security` and `/server/security`. They stay controllers because the password, the MFA state and "sign out"
  change or end the session: this browser gets a freshly issued cookie (other sessions end through the version
  digest or the account session epoch), and open LiveViews of the account are told to re-check.
  """
  use ReviewRelayWeb, :controller

  require Logger
  alias ReviewRelay.Actor
  alias ReviewRelay.Auth.{ClientIP, PasswordChange, Session, StepUp, TOTP}
  alias ReviewRelay.UserError
  alias ReviewRelayWeb.{AuthFeedback, UserAuth}

  plug ReviewRelayWeb.Plugs.BodyLimit, [max: 16_000] when action in [:password, :totp]
  plug ReviewRelayWeb.Plugs.BodyLimit, [max: 4_000] when action in [:sessions]
  plug :require_session

  defp require_session(conn, _opts) do
    case conn.assigns[:current_actor] do
      %Actor{kind: kind} when kind in [:user, :server_admin] -> conn
      _ -> conn |> send_resp(401, "Unauthorized") |> halt()
    end
  end

  # Demo mode (`ReviewRelay.DemoMode`): the shared demo accounts keep their sessions and 2FA settings.
  defp demo_guarded(conn, action, fun) do
    case ReviewRelay.DemoMode.guard(action) do
      :ok ->
        fun.(conn)

      {:error, _} ->
        {message, detail} = ReviewRelay.DemoMode.refused_pair(action)
        AuthFeedback.error(conn, back(conn.assigns.current_actor), message, detail)
    end
  end

  defp back(%Actor{kind: :server_admin}), do: "/server/security"
  defp back(_), do: "/security"

  # ------------------------------------------------------------------------------------------- password

  def password(conn, params) do
    actor = conn.assigns.current_actor
    ip = ClientIP.from_conn(conn)

    input = %{
      current_password: to_string(params["currentPassword"] || ""),
      new_password: to_string(params["newPassword"] || ""),
      confirm_password: to_string(params["confirmPassword"] || "")
    }

    {result, min} =
      case actor do
        %Actor{kind: :server_admin, server_admin_id: id} ->
          {PasswordChange.change_server(id, input, ip), PasswordChange.server_min_length()}

        %Actor{tenant_id: tid, user_id: uid} ->
          {PasswordChange.change_tenant(tid, uid, input, ip), PasswordChange.tenant_min_length()}
      end

    case result do
      :ok ->
        audit(actor, "password_changed")

        conn
        |> renew_session()
        |> AuthFeedback.success(
          back(actor),
          UserError.new(
            "Dein Passwort wurde geändert. Alle anderen Sitzungen wurden abgemeldet.",
            "Your password was changed. All other sessions were signed out."
          )
        )

      {:error, reason} ->
        if reason == :current_invalid, do: audit(actor, "password_change_failed")
        {error, detail} = PasswordChange.error(reason, min)
        AuthFeedback.error(conn, back(actor), error, detail)
    end
  rescue
    error ->
      Logger.error("[security] password change failed: #{Exception.message(error)}")
      AuthFeedback.generic(conn, back(conn.assigns.current_actor))
  end

  # ------------------------------------------------------------------------------------------- sessions

  def sessions(conn, params), do: demo_guarded(conn, :sessions_revoke, &do_sessions(&1, params))

  defp do_sessions(conn, params) do
    actor = conn.assigns.current_actor
    session = UserAuth.current_session(conn)

    case params["action"] do
      action when action in ["others", "all"] ->
        Session.bump_epoch(Session.account_key(session))
        audit(actor, "sessions_revoked", %{keepCurrent: action == "others"})

        if action == "all" do
          login = if actor.kind == :server_admin, do: "/server/login", else: "/login"

          conn
          |> UserAuth.log_out()
          |> AuthFeedback.success(
            login,
            UserError.new("Du wurdest auf allen Geräten abgemeldet.", "You were signed out on all devices.")
          )
        else
          conn
          |> UserAuth.reissue()
          |> AuthFeedback.success(
            back(actor),
            UserError.new("Alle anderen Sitzungen wurden abgemeldet.", "All other sessions were signed out.")
          )
        end

      _ ->
        AuthFeedback.error(conn, back(actor), UserError.new("Unbekannte Sitzungsaktion.", "Unknown session action."))
    end
  rescue
    error ->
      Logger.error("[security] session revocation failed: #{Exception.message(error)}")
      AuthFeedback.generic(conn, back(conn.assigns.current_actor))
  end

  # ------------------------------------------------------------------------------------------- totp

  def totp(conn, params), do: demo_guarded(conn, :totp, &do_totp(&1, params))

  defp do_totp(conn, params) do
    actor = conn.assigns.current_actor
    account = account(actor)
    ip = ClientIP.from_conn(conn)
    password = to_string(params["password"] || "")

    case params["action"] do
      "start" ->
        if password_ok?(actor, password, ip) do
          case TOTP.begin(account) do
            {:ok, _} ->
              audit(actor, "mfa_setup_started")

              AuthFeedback.success(
                conn,
                back(actor),
                UserError.new(
                  "2FA-Einrichtung wurde gestartet. Secret und Recovery-Codes werden unten einmalig angezeigt.",
                  "2FA setup has started. The secret and recovery codes are shown below once."
                )
              )

            {:error, _} ->
              AuthFeedback.generic(conn, back(actor))
          end
        else
          AuthFeedback.error(
            conn,
            back(actor),
            UserError.new(
              "Zur Einrichtung von 2FA ist das aktuelle Passwort erforderlich.",
              "Your current password is required to set up 2FA."
            )
          )
        end

      "confirm" ->
        if TOTP.confirm(account, to_string(params["code"] || "")) do
          audit(actor, "mfa_enabled")

          conn
          |> renew_session()
          |> AuthFeedback.success(
            back(actor),
            UserError.new(
              "TOTP-2FA wurde aktiviert. Andere bestehende Sessions wurden ungültig.",
              "TOTP 2FA has been enabled. Other existing sessions have been invalidated."
            )
          )
        else
          AuthFeedback.error(
            conn,
            back(actor),
            UserError.new("Der TOTP-Code ist nicht korrekt.", "The TOTP code is incorrect.")
          )
        end

      "disable" ->
        if password_ok?(actor, password, ip) do
          TOTP.disable(account)
          audit(actor, "mfa_disabled")

          conn
          |> renew_session()
          |> AuthFeedback.success(
            back(actor),
            UserError.new(
              "TOTP-2FA wurde deaktiviert. Andere bestehende Sessions wurden ungültig.",
              "TOTP 2FA has been disabled. Other existing sessions have been invalidated."
            )
          )
        else
          AuthFeedback.error(
            conn,
            back(actor),
            UserError.new("Passwort ist nicht korrekt.", "The password is incorrect.")
          )
        end

      _ ->
        AuthFeedback.error(conn, back(actor), UserError.new("Unbekannte 2FA-Aktion.", "Unknown 2FA action."))
    end
  rescue
    error ->
      Logger.error("[security] TOTP action failed: #{Exception.message(error)}")
      AuthFeedback.generic(conn, back(conn.assigns.current_actor))
  end

  # ------------------------------------------------------------------------------------------- helpers

  defp account(%Actor{kind: :server_admin, server_admin_id: id}), do: {:server, id}
  defp account(%Actor{tenant_id: tid, user_id: uid}), do: {:tenant, tid, uid}

  defp password_ok?(_actor, password, _ip) when byte_size(password) == 0, do: false

  defp password_ok?(%Actor{kind: :server_admin, server_admin_id: id}, password, ip),
    do: String.length(password) <= 1024 and StepUp.server_password_ok?(id, password, ip)

  defp password_ok?(%Actor{tenant_id: tid, user_id: uid}, password, ip),
    do: String.length(password) <= 1024 and StepUp.tenant_password_ok?(tid, uid, password, ip)

  # This browser keeps a freshly issued session; open LiveViews of the account re-check theirs.
  defp renew_session(conn) do
    session = UserAuth.current_session(conn)
    conn = UserAuth.reissue(conn)

    if session,
      do: Phoenix.PubSub.broadcast(ReviewRelay.PubSub, "account:" <> Session.account_key(session), :sessions_revoked)

    conn
  end

  defp audit(actor, action, detail \\ nil)

  defp audit(%Actor{kind: :server_admin, server_admin_id: id}, action, detail) do
    ReviewRelay.ControlAudit.log("server_admin." <> action, server_admin_id: id, detail: detail)
  end

  defp audit(%Actor{tenant_id: tid, user: user}, action, detail) do
    ReviewRelay.Audit.log(tid, "user." <> action,
      entity_type: "user",
      entity_id: user.id,
      user_id: user.id,
      actor: "web:#{user.username}",
      detail: detail
    )
  end
end
