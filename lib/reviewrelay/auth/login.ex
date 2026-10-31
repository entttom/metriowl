defmodule ReviewRelay.Auth.Login do
  @moduledoc """
  Password sign-in and the TOTP second step (`src/app/api/auth/login/*`, `src/app/api/auth/server/login/*`).

  Tenant users sign in with their email only: the login directory (HMAC digests) names exactly one tenant and user.
  Unknown, ambiguous or disabled accounts spend the same Argon2 work as a real check (constant-time reject) and get
  the same answer. Throttle check → password check → record run under a per-email (per-account) and per-IP lock, so
  a burst of parallel requests cannot all pass before the first failure is recorded.
  """

  alias ReviewRelay.Accounts.User
  alias ReviewRelay.Auth.{IpThrottle, LoginThrottle, Passwords, ServerAdmins, TOTP}
  alias ReviewRelay.{Tenancy, UserError}
  require Logger

  @directory_scope "tenant-directory"
  @email ~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/
  @server_email ~r/^\S+@\S+\.\S+$/

  def directory_scope, do: @directory_scope

  @type result ::
          {:session, String.t(), User.t()}
          | {:mfa, String.t(), User.t()}
          | {:error, :invalid | :missing | {:ip_blocked, pos_integer()} | {:throttled, pos_integer()}}

  # ------------------------------------------------------------------------------------------- tenant

  @doc "Tenant password login. `{:session | :mfa, tenant_id, user}` or `{:error, reason}`."
  def tenant(email, password, client_ip) do
    email = email |> to_string() |> String.trim() |> String.downcase()
    password = to_string(password || "")
    ip_state = IpThrottle.status("login", client_ip)

    cond do
      ip_state.blocked ->
        {:error, {:ip_blocked, ip_state.retry_after_seconds}}

      String.length(email) > 254 or not Regex.match?(@email, email) or String.length(password) > 1024 ->
        {:error, :invalid}

      password == "" ->
        {:error, :missing}

      true ->
        keys = ["login-throttle:#{@directory_scope}:#{email}"] ++ ip_keys("login", client_ip)

        ReviewRelay.KeyLock.with_locks(keys, fn -> verify_tenant(email, password, client_ip) end)
        |> finish_tenant()
    end
  end

  defp verify_tenant(email, password, client_ip) do
    ip_now = IpThrottle.status("login", client_ip)
    throttle = LoginThrottle.status(@directory_scope, email)

    cond do
      ip_now.blocked ->
        {:error, {:ip_blocked, ip_now.retry_after_seconds}}

      throttle.blocked ->
        {:error, {:throttled, throttle.retry_after_seconds}}

      true ->
        candidates = ReviewRelay.LoginDirectory.candidates(email)

        match =
          case candidates do
            [candidate] -> check_candidate(candidate, email, password)
            _ -> reject(password)
          end

        if match do
          LoginThrottle.clear(@directory_scope, email)
          {:ok, match}
        else
          failed = LoginThrottle.record_failure(@directory_scope, email)
          IpThrottle.record("login", client_ip)

          case candidates do
            [candidate] -> {:failed, candidate, failed}
            _ -> {:error, :invalid}
          end
        end
    end
  end

  defp check_candidate(candidate, email, password) do
    case Ash.get(User, candidate.user_id, Tenancy.system_opts(candidate.tenant_id, not_found_error?: false)) do
      {:ok, %User{enabled: true} = user} ->
        if normalize(user.email) == email and Passwords.verify(password, user.password_hash),
          do: {candidate.tenant_id, upgrade_tenant_hash(candidate.tenant_id, user, password)}

      _ ->
        reject(password)
    end
  end

  defp finish_tenant({:ok, {tenant_id, %User{} = user}}) do
    if user.totp_enabled do
      {:mfa, tenant_id, user}
    else
      record_tenant_login(tenant_id, user, "web:#{user.email}", %{resolvedBy: "email_directory"})
      {:session, tenant_id, user}
    end
  end

  # Security review finding 8: failed sign-ins of a known account are audited in its tenant (unknown emails are
  # not: they belong to no tenant, and the per-IP throttle already limits them).
  defp finish_tenant({:failed, %{tenant_id: tenant_id, user_id: user_id}, failed}) do
    audit_tenant_failure(tenant_id, user_id, "user.login_failed", failed)
    {:error, :invalid}
  end

  defp finish_tenant({:error, _} = error), do: error

  @doc "Second step of a tenant login. `{:session, user}` or `{:error, reason}`."
  def tenant_mfa(tenant_id, user_id, code, client_ip) do
    code = code |> to_string() |> String.trim()
    scope = "tenant:#{tenant_id}"

    # Status check → TOTP check → record run under the account and per-IP locks that step-up uses as well
    # (security review finding 3): parallel guesses are serialized and every failure is counted before the next try.
    result =
      ReviewRelay.KeyLock.with_locks(["login-throttle:#{scope}:#{user_id}" | ip_keys("mfa", client_ip)], fn ->
        ip_state = IpThrottle.status("mfa", client_ip)

        with false <- ip_state.blocked && {:ip_blocked, ip_state.retry_after_seconds},
             {:ok, %User{enabled: true} = user} <-
               Ash.get(User, user_id, Tenancy.system_opts(tenant_id, not_found_error?: false)),
             throttle = LoginThrottle.status(scope, user.id),
             false <- throttle.blocked && {:throttled, throttle.retry_after_seconds} do
          if TOTP.verify({:tenant, tenant_id, user.id}, code) do
            LoginThrottle.clear(scope, user.id)
            {:ok, user}
          else
            failed = LoginThrottle.record_failure(scope, user.id)
            IpThrottle.record("mfa", client_ip)
            {:failed, user, failed}
          end
        else
          {:ip_blocked, seconds} -> {:error, {:ip_blocked, seconds}}
          {:throttled, seconds} -> {:error, {:throttled, seconds}}
          _ -> {:error, :invalid}
        end
      end)

    case result do
      {:ok, user} ->
        record_tenant_login(tenant_id, user, "web:#{user.username}", %{resolvedBy: "login_directory", mfa: true})
        {:session, user}

      {:failed, user, failed} ->
        audit_tenant_failure(tenant_id, user.id, "user.mfa_failed", failed)
        {:error, :wrong_code}

      {:error, _} = error ->
        error
    end
  end

  @doc "Updates `last_login_at` and writes `user.login` (or the given event) to the tenant audit log."
  def record_tenant_login(tenant_id, user, actor, detail, event \\ "user.login") do
    user
    |> Ash.Changeset.for_update(:record_login, %{last_login_at: DateTime.utc_now()})
    |> Ash.update(Tenancy.system_opts(tenant_id))

    ReviewRelay.Audit.log(tenant_id, event,
      entity_type: "user",
      entity_id: user.id,
      user_id: user.id,
      actor: actor,
      detail: detail
    )
  end

  # ------------------------------------------------------------------------------------------- server

  @doc "Server-admin password login. `{:session | :mfa, admin}` or `{:error, reason}`."
  def server(email, password, client_ip) do
    email = email |> to_string() |> String.trim() |> String.downcase()
    password = to_string(password || "")
    ip_state = IpThrottle.status("login", client_ip)

    cond do
      ip_state.blocked ->
        {:error, {:ip_blocked, ip_state.retry_after_seconds}}

      String.length(email) > 254 or not Regex.match?(@server_email, email) or String.length(password) > 1024 ->
        {:error, :invalid}

      password == "" ->
        {:error, :missing}

      true ->
        keys = ["login-throttle:server-email:#{email}"] ++ ip_keys("login", client_ip)

        ReviewRelay.KeyLock.with_locks(keys, fn -> verify_server(email, password, client_ip) end)
        |> finish_server()
    end
  end

  defp verify_server(email, password, client_ip) do
    ip_now = IpThrottle.status("login", client_ip)
    admin = ServerAdmins.find_by_email(email)
    throttle = if admin, do: LoginThrottle.status("server", admin.id), else: %{blocked: false}

    cond do
      ip_now.blocked ->
        {:error, {:ip_blocked, ip_now.retry_after_seconds}}

      throttle.blocked ->
        {:error, {:throttled, throttle.retry_after_seconds}}

      true ->
        ok =
          if admin && admin.enabled,
            do: Passwords.verify(password, admin.password_hash),
            else: Passwords.reject_constant_time(password)

        if admin && ok do
          LoginThrottle.clear("server", admin.id)
          {:ok, upgrade_server_hash(admin, password)}
        else
          IpThrottle.record("login", client_ip)

          if admin && admin.enabled,
            do: {:failed, admin, LoginThrottle.record_failure("server", admin.id)},
            else: {:error, :invalid}
        end
    end
  end

  defp finish_server({:ok, admin}) do
    if admin.totp_enabled do
      {:mfa, admin}
    else
      ServerAdmins.record_login(admin)
      ReviewRelay.ControlAudit.log("server_admin.login", server_admin_id: admin.id)
      {:session, admin}
    end
  end

  defp finish_server({:failed, admin, failed}) do
    ReviewRelay.ControlAudit.log("server_admin.login_failed", server_admin_id: admin.id, detail: failure_detail(failed))
    {:error, :invalid}
  end

  defp finish_server({:error, _} = error), do: error

  @doc "Second step of a server-admin login."
  def server_mfa(admin_id, code, client_ip) do
    code = code |> to_string() |> String.trim()

    result =
      ReviewRelay.KeyLock.with_locks(["login-throttle:server:#{admin_id}" | ip_keys("mfa", client_ip)], fn ->
        ip_state = IpThrottle.status("mfa", client_ip)

        case ServerAdmins.get(admin_id) do
          _ when ip_state.blocked ->
            {:error, {:ip_blocked, ip_state.retry_after_seconds}}

          %{enabled: true} = admin ->
            throttle = LoginThrottle.status("server", admin.id)

            cond do
              throttle.blocked ->
                {:error, {:throttled, throttle.retry_after_seconds}}

              TOTP.verify({:server, admin.id}, code) ->
                LoginThrottle.clear("server", admin.id)
                {:ok, admin}

              true ->
                failed = LoginThrottle.record_failure("server", admin.id)
                IpThrottle.record("mfa", client_ip)
                {:failed, admin, failed}
            end

          _ ->
            {:error, :invalid}
        end
      end)

    case result do
      {:ok, admin} ->
        ServerAdmins.record_login(admin)
        ReviewRelay.ControlAudit.log("server_admin.login", server_admin_id: admin.id, detail: %{mfa: true})
        {:session, admin}

      {:failed, admin, failed} ->
        ReviewRelay.ControlAudit.log("server_admin.mfa_failed",
          server_admin_id: admin.id,
          detail: failure_detail(failed)
        )

        {:error, :wrong_code}

      {:error, _} = error ->
        error
    end
  end

  # ------------------------------------------------------------------------------------------- texts

  def invalid_error,
    do: UserError.new("Anmeldedaten sind nicht korrekt.", "The sign-in credentials are incorrect.")

  def missing_error,
    do:
      UserError.new(
        "Bitte E-Mail-Adresse und Passwort eingeben.",
        "Please enter your email address and password."
      )

  def throttled_error,
    do: UserError.new("Zu viele fehlgeschlagene Anmeldeversuche.", "Too many failed sign-in attempts.")

  def mfa_throttled_error, do: UserError.new("Zu viele fehlgeschlagene 2FA-Versuche.", "Too many failed 2FA attempts.")

  def wrong_code_error,
    do: UserError.new("Der 2FA- oder Recovery-Code ist nicht korrekt.", "The 2FA or recovery code is incorrect.")

  def invalid_code_error,
    do:
      UserError.new(
        "Bitte einen gültigen 2FA- oder Recovery-Code eingeben.",
        "Please enter a valid 2FA or recovery code."
      )

  def expired_error,
    do:
      UserError.new(
        "Die Anmeldung ist abgelaufen. Bitte erneut anmelden.",
        "The sign-in has expired. Please sign in again."
      )

  def setup_error,
    do: UserError.new("ReviewRelay muss zuerst eingerichtet werden.", "ReviewRelay must be set up first.")

  # Imported scrypt hashes of the Node.js version (`mix reviewrelay.import_sqlite`) are replaced by Argon2id after
  # a successful password login, before the session is created (the session version digest covers the hash). As in
  # `src/app/api/auth/login/route.ts`, a failed upgrade only logs a warning and the login continues.
  # Step-up checks do not upgrade: the new hash would end the session that is being re-authenticated.
  defp upgrade_tenant_hash(tenant_id, %User{} = user, password) do
    if Passwords.needs_rehash?(user.password_hash) do
      user
      |> Ash.Changeset.for_update(:update_security, %{password_hash: Passwords.hash(password)})
      |> Ash.update(Tenancy.system_opts(tenant_id))
      |> case do
        {:ok, upgraded} ->
          upgraded

        {:error, _} ->
          Logger.warning("[web] password rehash on login failed")
          user
      end
    else
      user
    end
  rescue
    _ ->
      Logger.warning("[web] password rehash on login failed")
      user
  end

  defp upgrade_server_hash(admin, password) do
    if Passwords.needs_rehash?(admin.password_hash) do
      admin
      |> Ash.Changeset.for_update(:update_security, %{password_hash: Passwords.hash(password)})
      |> Ash.update(actor: ReviewRelay.Actor.system())
      |> case do
        {:ok, upgraded} ->
          upgraded

        {:error, _} ->
          Logger.warning("[server] password rehash on login failed")
          admin
      end
    else
      admin
    end
  rescue
    _ ->
      Logger.warning("[server] password rehash on login failed")
      admin
  end

  defp reject(password) do
    Passwords.reject_constant_time(password)
    nil
  end

  defp ip_keys(bucket, ip), do: ["ip-throttle:#{bucket}:#{ip || "unknown"}"]

  defp audit_tenant_failure(tenant_id, user_id, event, failed) do
    ReviewRelay.Audit.log(tenant_id, event,
      entity_type: "user",
      entity_id: user_id,
      user_id: user_id,
      actor: "auth",
      detail: failure_detail(failed)
    )
  end

  defp failure_detail(%{failures: failures, blocked: blocked}), do: %{failures: failures, locked: blocked}

  defp normalize(nil), do: ""
  defp normalize(value), do: value |> to_string() |> String.trim() |> String.downcase()
end
