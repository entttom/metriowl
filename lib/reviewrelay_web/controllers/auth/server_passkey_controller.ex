defmodule ReviewRelayWeb.ServerPasskeyController do
  @moduledoc """
  JSON endpoints of server-admin passkeys (`src/app/api/auth/server-passkey/*`,
  `src/app/api/server/security/passkeys/register/*`). Same rules as tenant passkeys; decoy seed `server:<email>`,
  throttle scope `server`, control audit events.
  """
  use ReviewRelayWeb, :controller

  require Logger

  plug ReviewRelayWeb.Plugs.DemoGuard, :passkeys when action in [:register_options, :register_verify]

  alias ReviewRelay.Auth.{
    ClientIP,
    IpThrottle,
    Login,
    LoginThrottle,
    ServerAdmins,
    ServerPasskeys,
    StepUp,
    Tokens,
    WebAuthn
  }

  alias ReviewRelay.UserError
  alias ReviewRelayWeb.{AuthFeedback, PasskeyController, ThrottleResponses, UserAuth}

  @email ~r/^\S+@\S+\.\S+$/

  def login_options(conn, params) do
    ip_state = IpThrottle.consume("passkey-options", ClientIP.from_conn(conn))
    email = params["email"] |> to_string() |> String.trim() |> String.downcase()

    cond do
      ip_state.blocked ->
        ThrottleResponses.ip_blocked_json(conn, ip_state.retry_after_seconds)

      PasskeyController.too_large?(conn, 16_000) or email == "" or String.length(email) > 254 or
          not Regex.match?(@email, email) ->
        bad_request(conn, unavailable())

      true ->
        case PasskeyController.relying_party(conn) do
          {:ok, rp} -> server_options(conn, rp, email)
          _ -> bad_request(conn, unavailable())
        end
    end
  rescue
    error ->
      Logger.error("[server-passkeys] authentication options failed: #{Exception.message(error)}")
      bad_request(conn, unavailable())
  end

  defp server_options(conn, rp, email) do
    admin = ServerAdmins.find_by_email(email)

    with %{enabled: true} <- admin,
         true <- ServerPasskeys.count(admin.id) > 0,
         false <- LoginThrottle.status("server", admin.id).blocked,
         {:ok, %{options: options, challenge_id: challenge_id}} <-
           ServerPasskeys.authentication_options(admin.id, rp) do
      ok(conn, %{
        options: options,
        challengeId: Tokens.server_passkey_login_handle(%{admin_id: admin.id, challenge_id: challenge_id})
      })
    else
      _ ->
        ok(conn, %{
          options: WebAuthn.decoy_options(rp, "server:#{email}"),
          challengeId: Tokens.server_passkey_login_handle(nil)
        })
    end
  end

  def login_verify(conn, params) do
    ip = ClientIP.from_conn(conn)
    ip_state = IpThrottle.status("passkey", ip)

    cond do
      ip_state.blocked ->
        ThrottleResponses.ip_blocked_json(conn, ip_state.retry_after_seconds)

      ServerAdmins.setup_required?() ->
        conn |> put_status(409) |> json(%{error: AuthFeedback.text(conn, Login.setup_error())})

      PasskeyController.too_large?(conn, 64_000) ->
        bad_request(conn, failed())

      true ->
        verify_login(conn, params, ip)
    end
  end

  defp verify_login(conn, params, ip) do
    with {:ok, %{admin_id: admin_id, challenge_id: cid}} <-
           Tokens.decode_server_passkey_login_handle(params["challengeId"]),
         %{} = response <- params["response"],
         %{enabled: true} = admin <- ServerAdmins.get(admin_id) do
      throttle = LoginThrottle.status("server", admin.id)

      if throttle.blocked do
        conn
        |> put_resp_header("retry-after", to_string(throttle.retry_after_seconds))
        |> AuthFeedback.no_store()
        |> put_status(429)
        |> json(%{
          error: AuthFeedback.text(conn, Login.throttled_error()),
          retryAfterSeconds: throttle.retry_after_seconds
        })
      else
        case ServerPasskeys.verify_authentication(admin.id, cid, response) do
          {:ok, credential_id} ->
            LoginThrottle.clear("server", admin.id)
            ServerAdmins.record_login(admin)

            ReviewRelay.ControlAudit.log("server_admin.passkey_login",
              server_admin_id: admin.id,
              detail: %{credentialId: credential_id}
            )

            conn
            |> UserAuth.log_in_server_admin(admin.id)
            |> delete_session("return_to")
            |> ok(%{verified: true, redirect: "/server/tenants"})

          {:error, reason} ->
            IpThrottle.record("passkey", ip)
            LoginThrottle.record_failure("server", admin.id)
            Logger.warning("[server-passkeys] authentication failed: #{inspect(reason)}")
            bad_request(conn, failed())
        end
      end
    else
      _ -> bad_request(conn, failed())
    end
  rescue
    error ->
      IpThrottle.record("passkey", ip)
      Logger.error("[server-passkeys] authentication failed: #{Exception.message(error)}")
      bad_request(conn, failed())
  end

  def register_options(conn, params) do
    case conn.assigns[:current_actor] do
      %ReviewRelay.Actor{kind: :server_admin, server_admin_id: admin_id} ->
        ip = ClientIP.from_conn(conn)

        with :ok <- StepUp.verify_server(admin_id, %{password: params["password"], code: params["code"]}, ip),
             {:ok, rp} <- PasskeyController.relying_party(conn),
             {:ok, %{options: options, challenge_id: challenge_id}} <-
               ServerPasskeys.registration_options(admin_id, rp) do
          ok(conn, %{options: options, challengeId: challenge_id})
        else
          {:error, :reauth_required} ->
            bad_request(
              conn,
              UserError.new(
                "Passwort oder gültiger TOTP-/Recovery-Code erforderlich.",
                "Password or a valid TOTP/recovery code is required."
              )
            )

          _ ->
            bad_request(conn, registration_failed())
        end

      _ ->
        unauthorized(conn)
    end
  end

  def register_verify(conn, params) do
    case conn.assigns[:current_actor] do
      %ReviewRelay.Actor{kind: :server_admin, server_admin_id: admin_id} ->
        cond do
          PasskeyController.too_large?(conn, 64_000) ->
            conn |> put_status(413) |> json(%{error: "Payload too large"})

          not is_binary(params["challengeId"]) or params["challengeId"] == "" or not is_map(params["response"]) ->
            bad_request(conn, UserError.new("Ungültige Anfrage.", "Invalid request."))

          true ->
            case ServerPasskeys.verify_registration(
                   admin_id,
                   params["challengeId"],
                   params["response"],
                   params["deviceName"]
                 ) do
              {:ok, result} ->
                ReviewRelay.ControlAudit.log("server_admin.passkey_registered",
                  server_admin_id: admin_id,
                  detail: %{passkeyId: result.id}
                )

                ok(conn, %{verified: true, id: result.id, credentialId: result.credential_id})

              {:error, reason} ->
                Logger.warning("[server-passkeys] registration verification failed: #{inspect(reason)}")
                bad_request(conn, registration_failed())
            end
        end

      _ ->
        unauthorized(conn)
    end
  rescue
    error ->
      Logger.error("[server-passkeys] registration verification failed: #{Exception.message(error)}")
      bad_request(conn, registration_failed())
  end

  defp ok(conn, body), do: conn |> AuthFeedback.no_store() |> json(body)

  defp bad_request(conn, error),
    do: conn |> AuthFeedback.no_store() |> put_status(400) |> json(%{error: AuthFeedback.text(conn, error)})

  defp unauthorized(conn), do: conn |> put_status(401) |> json(%{error: "Unauthorized"})

  defp unavailable, do: UserError.new("Passkey-Anmeldung ist nicht verfügbar.", "Passkey sign-in is not available.")
  defp failed, do: UserError.new("Passkey-Anmeldung fehlgeschlagen.", "Passkey sign-in failed.")

  defp registration_failed,
    do: UserError.new("Passkey-Registrierung fehlgeschlagen.", "Passkey registration failed.")
end
