defmodule MetriOwl.Auth.StepUp do
  @moduledoc """
  Step-up (sudo mode) before critical actions (owner: Auth, port of `src/lib/security-step-up.ts`).

  * Checks share the persistent login throttle of the account (`tenant:<tid>` + user id, `server` + admin id) and
    the per-IP `step-up` bucket; status check → verification → record run under a per-account and per-IP advisory
    lock, so a burst of parallel requests cannot all pass before the first failure is recorded.
  * A successful inline confirmation (`stepUpPassword` / `stepUpCode`) elevates exactly the current session (its
    jti) for 10 minutes (`security_step_up_windows`, keyed by a hash of account and jti). Logout and "sign out
    everywhere" end the session and with it the window; a stolen cookie of another session is never elevated.
  * Window actions (tenant admins): API token creation, OIDC settings, external backup settings, creating an admin,
    and user updates that change role, sign-in email or password or re-enable an admin. Per-action checks (no
    window): passkey registration/removal, TOTP setup/disable, password change and the server recovery kit.
  * Security review finding 4 added (via `MetriOwlWeb.StepUpGuard`): webhooks, SMTP, Telegram bots/targets,
    Slack/Teams channels and user links, App Store Connect and Google Play credentials, a new OpenAI key and the
    GitHub App (window), and server tenant create/enable/disable and runtime settings (per action).
  * API credentials (`kind: :api_token`) pass when they were confirmed by step-up at creation and hold an effective
    `manage` permission (`MetriOwl.Auth.Permissions`); audited as `security.step_up_credential`.
  * `verify/3` re-checks the stored account for tenant users (enabled admin of an enabled tenant), also inside the
    window (finding 1), and audits every outcome (finding 8).
  """

  require Ash.Query
  alias MetriOwl.Accounts.User
  alias MetriOwl.Actor
  alias MetriOwl.Auth.{IpThrottle, LoginThrottle, Passwords, ServerAdmins, TOTP}
  alias MetriOwl.Control.SecurityStepUpWindow, as: Window
  alias MetriOwl.{Tenancy, UserError}

  @window_ms 10 * 60_000
  @system [actor: Actor.system()]

  @platform_actions ["api_token_create", "oidc_save"]
  @operations_actions ["backup_save"]

  def window_ms, do: @window_ms
  def platform_actions, do: @platform_actions
  def operations_actions, do: @operations_actions

  # ------------------------------------------------------------------------------------------- contract

  @doc "True while the session (jti) has a valid 10-minute step-up window."
  def active?(%Actor{session_jti: jti} = actor) when is_binary(jti) and jti != "" do
    case account(actor) do
      nil ->
        false

      account ->
        hash = window_hash(jti)
        now = DateTime.utc_now()

        Window
        |> Ash.Query.filter(jti_hash == ^hash and account == ^account and elevated_until > ^now)
        |> Ash.exists?(@system)
    end
  rescue
    _ -> false
  end

  def active?(_actor), do: false

  @doc """
  Verifies `%{"stepUpPassword" => …, "stepUpCode" => …}` for the actor and opens the window. Returns `:ok` or
  `{:error, %MetriOwl.UserError{}}`.

  Tenant users pass while their session is inside the window (`requireStepUpOrInline`). Server administrators are
  checked per action (password or code, also accepted as `password` / `code`); no window is opened for them.
  """
  def verify(actor, params, client_ip \\ nil)

  def verify(%Actor{kind: :user, tenant_id: tid, user_id: uid, session_jti: jti} = actor, params, client_ip)
      when is_binary(tid) and is_binary(uid) and is_binary(jti) and jti != "" do
    cond do
      # Security review finding 1: every step-up action is a tenant-admin action. The actor of an open LiveView may
      # be stale, so the stored account must still be an enabled admin, also inside the window.
      not current_admin?(tid, uid) ->
        {:error, forbidden_error()}

      active?(actor) ->
        :ok

      true ->
        verify_inline(actor, tid, uid, params, client_ip)
    end
  end

  def verify(%Actor{kind: :server_admin, server_admin_id: aid}, params, client_ip) when is_binary(aid) do
    password = to_string(param(params, "stepUpPassword") || param(params, "password") || "")
    code = (param(params, "stepUpCode") || param(params, "code") || "") |> to_string() |> String.trim()

    cond do
      password == "" and code == "" -> {:error, required_error()}
      verify_server(aid, %{password: password, code: code}, client_ip) == :ok -> :ok
      true -> {:error, incorrect_error()}
    end
  end

  # API credentials cannot answer a step-up per call. A credential that was confirmed by step-up when it was created
  # (web, with expiry) and holds an effective `manage` permission stands in for it; the API operation has already
  # checked the specific `manage` permission of the action. Audited on every use.
  def verify(%Actor{kind: :api_token, credential_confirmed?: true, tenant_id: tid, user_id: uid} = actor, _params, _ip)
      when is_binary(tid) and is_binary(uid) do
    cond do
      not Enum.any?(actor.scopes, &MetriOwl.Auth.Permissions.manage?/1) ->
        {:error, required_error()}

      not current_admin?(tid, uid) ->
        {:error, forbidden_error()}

      true ->
        MetriOwl.Audit.log(tid, "security.step_up_credential",
          entity_type: "api_token",
          entity_id: actor.token_id,
          actor: actor
        )

        :ok
    end
  end

  def verify(_actor, _params, _client_ip), do: {:error, required_error()}

  defp current_admin?(tenant_id, user_id) do
    match?(%User{role: "admin"}, load_user(tenant_id, user_id)) and MetriOwl.Tenants.enabled(tenant_id) != nil
  end

  defp verify_inline(actor, tid, uid, params, client_ip) do
    password = to_string(param(params, "stepUpPassword") || "")
    code = params |> param("stepUpCode") |> to_string() |> String.trim()

    cond do
      password == "" and code == "" ->
        {:error, required_error()}

      verify_tenant(tid, uid, %{password: password, code: code}, client_ip) == :ok ->
        start_window(actor)
        :ok

      true ->
        {:error, incorrect_error()}
    end
  end

  # ------------------------------------------------------------------------------------------- checks

  @doc "Password or 2FA code of a tenant user, throttled. `:ok` or `{:error, :reauth_required}`."
  def verify_tenant(tenant_id, user_id, input, client_ip \\ nil) do
    case load_user(tenant_id, user_id) do
      nil ->
        {:error, :reauth_required}

      user ->
        password = to_string(input[:password] || "")
        code = input[:code] |> to_string() |> String.trim()

        if String.length(password) > 1024 or String.length(code) > 128 do
          {:error, :reauth_required}
        else
          throttled("tenant:#{tenant_id}", user_id, client_ip, fn ->
            (password != "" and Passwords.verify(password, user.password_hash)) or
              (user.totp_enabled and code != "" and TOTP.verify({:tenant, tenant_id, user_id}, code))
          end)
        end
    end
  end

  @doc "Password or 2FA code of a server administrator, throttled."
  def verify_server(admin_id, input, client_ip \\ nil) do
    case ServerAdmins.get(admin_id) do
      %{enabled: true} = admin ->
        password = to_string(input[:password] || "")
        code = input[:code] |> to_string() |> String.trim()

        if String.length(password) > 1024 or String.length(code) > 128 do
          {:error, :reauth_required}
        else
          throttled("server", admin_id, client_ip, fn ->
            (password != "" and Passwords.verify(password, admin.password_hash)) or
              (admin.totp_enabled and code != "" and TOTP.verify({:server, admin_id}, code))
          end)
        end

      _ ->
        {:error, :reauth_required}
    end
  end

  @doc "Password-only re-authentication (2FA setup/disable, password change) with the same throttle."
  def tenant_password_ok?(tenant_id, user_id, password, client_ip \\ nil) do
    password = to_string(password || "")

    with %{} = user <- load_user(tenant_id, user_id),
         true <- password != "" and String.length(password) <= 1024 do
      throttled("tenant:#{tenant_id}", user_id, client_ip, fn -> Passwords.verify(password, user.password_hash) end) ==
        :ok
    else
      _ -> false
    end
  end

  def server_password_ok?(admin_id, password, client_ip \\ nil) do
    password = to_string(password || "")

    with %{enabled: true} = admin <- ServerAdmins.get(admin_id),
         true <- password != "" and String.length(password) <= 1024 do
      throttled("server", admin_id, client_ip, fn -> Passwords.verify(password, admin.password_hash) end) == :ok
    else
      _ -> false
    end
  end

  defp throttled(scope, account, client_ip, check) do
    keys = ["login-throttle:#{scope}:#{account}", "ip-throttle:step-up:#{client_ip || "unknown"}"]

    result =
      MetriOwl.KeyLock.with_locks(keys, fn ->
        cond do
          LoginThrottle.status(scope, account).blocked or IpThrottle.status("step-up", client_ip).blocked ->
            {:blocked, nil}

          check.() ->
            LoginThrottle.clear(scope, account)
            {:ok, nil}

          true ->
            failed = LoginThrottle.record_failure(scope, account)
            IpThrottle.record("step-up", client_ip)
            {:failed, failed}
        end
      end)

    audit(scope, account, result)

    case result do
      {:ok, _} -> :ok
      _ -> {:error, :reauth_required}
    end
  end

  # Security review finding 8: every step-up outcome is audited (success, failure with the lockout flag, and
  # attempts refused while the account or address is locked).
  defp audit(scope, account, {outcome, failed}) do
    {suffix, detail} =
      case outcome do
        :ok -> {"step_up_succeeded", nil}
        :failed -> {"step_up_failed", %{failures: failed.failures, locked: failed.blocked}}
        _ -> {"step_up_blocked", %{locked: true}}
      end

    case scope do
      "tenant:" <> tenant_id ->
        MetriOwl.Audit.log(tenant_id, "user." <> suffix,
          entity_type: "user",
          entity_id: account,
          user_id: account,
          actor: "auth",
          detail: detail
        )

      "server" ->
        MetriOwl.ControlAudit.log("server_admin." <> suffix, server_admin_id: account, detail: detail)

      _ ->
        :ok
    end
  end

  defp audit(_scope, _account, _result), do: :ok

  # ------------------------------------------------------------------------------------------- window

  @doc "Opens (or extends) the 10-minute window of the actor's session."
  def start_window(%Actor{session_jti: jti} = actor) when is_binary(jti) do
    case account(actor) do
      nil ->
        :error

      account ->
        now = DateTime.utc_now()
        if :rand.uniform() < 0.05, do: prune(now)

        Window
        |> Ash.Changeset.for_create(:create, %{
          jti_hash: window_hash(jti),
          account: account,
          elevated_until: DateTime.add(now, @window_ms, :millisecond)
        })
        |> Ash.create!(Keyword.merge(@system, upsert?: true, upsert_fields: [:account, :elevated_until]))

        :ok
    end
  end

  def end_window(%Actor{session_jti: jti} = actor) when is_binary(jti) do
    case account(actor) do
      nil ->
        :ok

      _account ->
        hash = window_hash(jti)

        Window
        |> Ash.Query.filter(jti_hash == ^hash)
        |> Ash.bulk_destroy!(:destroy, %{}, Keyword.merge(@system, strategy: [:atomic, :stream], return_errors?: true))

        :ok
    end
  end

  def end_window(_), do: :ok

  defp prune(now) do
    Window
    |> Ash.Query.filter(elevated_until < ^now)
    |> Ash.bulk_destroy(:destroy, %{}, Keyword.merge(@system, strategy: [:atomic, :stream], return_errors?: false))
  end

  defp account(%Actor{kind: :user, tenant_id: t, user_id: u}) when is_binary(t) and is_binary(u), do: "tenant:#{t}:#{u}"
  defp account(%Actor{kind: :server_admin, server_admin_id: a}) when is_binary(a), do: "server:#{a}"
  defp account(_), do: nil

  # Only the hashed jti is stored; the window is bound to the account it was opened for.
  defp window_hash(jti), do: MetriOwl.Crypto.sha256_hex("metriowl-step-up:" <> jti)

  # ------------------------------------------------------------------------------------------- rules

  @doc "Creating another admin is a privilege grant."
  def user_create_needs_step_up?(role), do: role == "admin"

  @doc """
  Role, sign-in email, password reset and re-enabling an admin account (also on the admin's own account). Display
  name, app access and disabling are not critical.
  """
  def user_update_needs_step_up?(target, next) do
    target_email = (target[:email] || "") |> to_string() |> String.trim() |> String.downcase()

    next.role != target.role or next.email != target_email or (next[:new_password] || "") != "" or
      (next.enabled and not target.enabled and next.role == "admin")
  end

  # ------------------------------------------------------------------------------------------- texts

  def required_error,
    do:
      UserError.new(
        "Bitte bestätige diese Aktion mit deinem Passwort oder 2FA-Code.",
        "Please confirm this action with your password or 2FA code."
      )

  def incorrect_error,
    do: UserError.new("Passwort oder 2FA-Code ist nicht korrekt.", "The password or 2FA code is incorrect.")

  def forbidden_error,
    do:
      UserError.new(
        "Für diese Aktion fehlt die Berechtigung. Bitte lade die Seite neu.",
        "You are not allowed to perform this action. Please reload the page."
      )

  @doc "Second line shown under a step-up error (`detailText` of the Node.js version)."
  def detail(%UserError{} = error) do
    cond do
      error == required_error() ->
        UserError.new(
          "Kritische Änderungen (Rollen, E-Mail, Passwörter, Admins, API-Tokens, SSO, Backups) erfordern eine erneute Bestätigung; danach gilt sie 10 Minuten für diese Sitzung.",
          "Critical changes (roles, email, passwords, admins, API tokens, SSO, backups) require re-confirmation; it then stays valid for 10 minutes in this session."
        )

      error == incorrect_error() ->
        UserError.new(
          "Nach mehreren Fehlversuchen wird die Bestätigung vorübergehend gesperrt.",
          "After several failed attempts, confirmation is temporarily locked."
        )

      true ->
        nil
    end
  end

  def detail(_), do: nil

  defp load_user(tenant_id, user_id) do
    case Ash.get(User, user_id, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, %User{enabled: true} = user} -> user
      _ -> nil
    end
  rescue
    _ -> nil
  end

  @param_atoms %{
    "stepUpPassword" => :stepUpPassword,
    "stepUpCode" => :stepUpCode,
    "password" => :password,
    "code" => :code
  }

  defp param(params, key) when is_map(params), do: Map.get(params, key) || Map.get(params, @param_atoms[key])
  defp param(_, _), do: nil
end
