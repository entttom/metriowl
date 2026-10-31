defmodule ReviewRelayWeb.PasskeyController do
  @moduledoc """
  JSON endpoints of tenant passkeys (`src/app/api/auth/passkey/*`, `src/app/api/security/passkeys/register/*`).

  * `login_options`: unknown emails, accounts without passkeys and throttled accounts get decoy options of the same
    200 shape; the challenge id is an opaque signed handle, never tenant/user ids. Request-counted IP bucket
    `passkey-options`; body ≤ 16 KB, JSON only.
  * `login_verify`: tenant and user come only from the signed handle; failures count in the account throttle and
    the `passkey` IP bucket; body ≤ 64 KB.
  * `register_options` / `register_verify`: signed-in user; options need the password or a 2FA/recovery code
    (throttled step-up); the device name is limited to 120 characters.
  """
  use ReviewRelayWeb, :controller

  require Logger
  plug ReviewRelayWeb.Plugs.DemoGuard, :passkeys when action in [:register_options, :register_verify]

  alias ReviewRelay.Accounts.User
  alias ReviewRelay.Auth.{ClientIP, IpThrottle, Login, LoginThrottle, Passkeys, StepUp, Tokens, WebAuthn}
  alias ReviewRelay.{Tenancy, UserError}
  alias ReviewRelayWeb.{AuthFeedback, ThrottleResponses, UserAuth}

  @email ~r/^\S+@\S+\.\S+$/

  # ------------------------------------------------------------------------------------------- login

  def login_options(conn, params) do
    ip_state = IpThrottle.consume("passkey-options", ClientIP.from_conn(conn))
    email = params["email"] |> to_string() |> String.trim() |> String.downcase()

    cond do
      ip_state.blocked ->
        ThrottleResponses.ip_blocked_json(conn, ip_state.retry_after_seconds)

      too_large?(conn, 16_000) or not json?(conn) or email == "" or String.length(email) > 254 or
          not Regex.match?(@email, email) ->
        bad_request(conn, unavailable())

      true ->
        case relying_party(conn) do
          {:ok, rp} -> options_for(conn, rp, email)
          _ -> bad_request(conn, unavailable())
        end
    end
  rescue
    error ->
      Logger.error("[passkeys] authentication options failed: #{Exception.message(error)}")
      bad_request(conn, unavailable())
  end

  defp options_for(conn, rp, email) do
    decoy = fn ->
      ok(conn, %{options: WebAuthn.decoy_options(rp, email), challengeId: Tokens.passkey_login_handle(nil)})
    end

    with [candidate] <- ReviewRelay.LoginDirectory.candidates(email),
         {:ok, %User{enabled: true} = user} <-
           Ash.get(User, candidate.user_id, Tenancy.system_opts(candidate.tenant_id, not_found_error?: false)),
         true <- normalize(user.email) == email,
         true <- Passkeys.count(candidate.tenant_id, user.id) > 0,
         false <- LoginThrottle.status("tenant:#{candidate.tenant_id}", user.id).blocked,
         {:ok, %{options: options, challenge_id: challenge_id}} <-
           Passkeys.authentication_options(candidate.tenant_id, user.id, rp) do
      ok(conn, %{
        options: options,
        challengeId:
          Tokens.passkey_login_handle(%{tenant_id: candidate.tenant_id, user_id: user.id, challenge_id: challenge_id})
      })
    else
      _ -> decoy.()
    end
  end

  def login_verify(conn, params) do
    ip = ClientIP.from_conn(conn)
    ip_state = IpThrottle.status("passkey", ip)

    cond do
      ip_state.blocked ->
        ThrottleResponses.ip_blocked_json(conn, ip_state.retry_after_seconds)

      too_large?(conn, 64_000) or not json?(conn) ->
        bad_request(conn, failed())

      true ->
        verify_login(conn, params, ip)
    end
  end

  defp verify_login(conn, params, ip) do
    with {:ok, %{tenant_id: tid, user_id: uid, challenge_id: cid}} <-
           Tokens.decode_passkey_login_handle(params["challengeId"]),
         %{} = response <- params["response"],
         %{} = tenant <- ReviewRelay.Tenants.enabled(tid),
         {:ok, %User{enabled: true} = user} <- Ash.get(User, uid, Tenancy.system_opts(tid, not_found_error?: false)) do
      scope = "tenant:#{tid}"
      throttle = LoginThrottle.status(scope, user.id)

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
        case Passkeys.verify_authentication(tid, user.id, cid, response) do
          {:ok, credential_id} ->
            LoginThrottle.clear(scope, user.id)

            Login.record_tenant_login(
              tid,
              user,
              "passkey:#{user.username}",
              %{credentialId: credential_id},
              "user.passkey_login"
            )

            conn
            |> UserAuth.log_in_tenant_user(tenant.id, user.id)
            |> delete_session("return_to")
            |> ok(%{verified: true, redirect: "/"})

          {:error, reason} ->
            LoginThrottle.record_failure(scope, user.id)
            IpThrottle.record("passkey", ip)
            Logger.warning("[passkeys] authentication verification failed: #{inspect(reason)}")
            bad_request(conn, failed())
        end
      end
    else
      _ -> bad_request(conn, failed())
    end
  rescue
    error ->
      IpThrottle.record("passkey", ip)
      Logger.error("[passkeys] authentication verification failed: #{Exception.message(error)}")
      bad_request(conn, failed())
  end

  # ------------------------------------------------------------------------------------------- registration

  def register_options(conn, params) do
    with %ReviewRelay.Actor{kind: :user, tenant_id: tid, user_id: uid} <- conn.assigns[:current_actor],
         :ok <- size_ok(conn, 16_000) do
      ip = ClientIP.from_conn(conn)

      with :ok <- StepUp.verify_tenant(tid, uid, %{password: params["password"], code: params["code"]}, ip),
           {:ok, rp} <- relying_party(conn),
           {:ok, %{options: options, challenge_id: challenge_id}} <-
             Passkeys.registration_options(tid, conn.assigns.current_user, rp) do
        ok(conn, %{options: options, challengeId: challenge_id})
      else
        {:error, :reauth_required} ->
          bad_request(
            conn,
            UserError.new(
              "Passwort oder gültiger TOTP-/Recovery-Code erforderlich.",
              "Password or a valid TOTP/recovery code required."
            )
          )

        _ ->
          bad_request(conn, registration_failed())
      end
    else
      :too_large -> conn |> put_status(413) |> json(%{error: "Payload too large"})
      _ -> unauthorized(conn)
    end
  end

  def register_verify(conn, params) do
    with %ReviewRelay.Actor{kind: :user, tenant_id: tid, user_id: uid} = actor <- conn.assigns[:current_actor],
         :ok <- size_ok(conn, 64_000) do
      case {params["challengeId"], params["response"]} do
        {challenge_id, %{} = response} when is_binary(challenge_id) and challenge_id != "" ->
          case Passkeys.verify_registration(tid, uid, challenge_id, response, params["deviceName"]) do
            {:ok, result} ->
              ReviewRelay.Audit.log(tid, "user.passkey_registered",
                entity_type: "user",
                entity_id: uid,
                actor: actor,
                detail: %{passkeyId: result.id}
              )

              ok(conn, %{verified: true, id: result.id, credentialId: result.credential_id})

            {:error, reason} ->
              Logger.warning("[passkeys] registration verification failed: #{inspect(reason)}")
              bad_request(conn, registration_failed())
          end

        _ ->
          bad_request(conn, UserError.new("Ungültige Anfrage.", "Invalid request."))
      end
    else
      :too_large -> conn |> put_status(413) |> json(%{error: "Payload too large"})
      _ -> unauthorized(conn)
    end
  rescue
    error ->
      Logger.error("[passkeys] registration verification failed: #{Exception.message(error)}")
      bad_request(conn, registration_failed())
  end

  # ------------------------------------------------------------------------------------------- helpers

  @doc false
  # Security review finding 9: the origin comes from REVIEWRELAY_BASE_URL when set (REVIEWRELAY_WEBAUTHN_ORIGIN still
  # wins), the request origin (forwarded headers only from trusted proxies) is the fallback.
  def relying_party(conn) do
    origin =
      case ReviewRelayWeb.OidcController.configured_base_url() do
        nil -> ReviewRelayWeb.RequestInfo.origin(conn)
        url -> WebAuthn.origin_of(url)
      end

    WebAuthn.relying_party(origin)
  end

  @doc false
  def too_large?(conn, max) do
    case conn |> get_req_header("content-length") |> List.first() |> to_string() |> Integer.parse() do
      {size, ""} -> size > max
      _ -> false
    end
  end

  @doc false
  def json?(conn) do
    conn |> get_req_header("content-type") |> List.first() |> to_string() |> String.downcase() =~ "application/json"
  end

  defp size_ok(conn, max), do: if(too_large?(conn, max), do: :too_large, else: :ok)

  defp ok(conn, body), do: conn |> AuthFeedback.no_store() |> json(body)

  defp bad_request(conn, error),
    do: conn |> AuthFeedback.no_store() |> put_status(400) |> json(%{error: AuthFeedback.text(conn, error)})

  defp unauthorized(conn), do: conn |> put_status(401) |> json(%{error: "Unauthorized"})

  defp unavailable, do: UserError.new("Passkey-Anmeldung ist nicht verfügbar.", "Passkey sign-in is not available.")
  defp failed, do: UserError.new("Passkey-Anmeldung fehlgeschlagen.", "Passkey sign-in failed.")

  defp registration_failed,
    do: UserError.new("Passkey-Registrierung fehlgeschlagen.", "Passkey registration failed.")

  defp normalize(nil), do: ""
  defp normalize(value), do: value |> String.trim() |> String.downcase()
end
