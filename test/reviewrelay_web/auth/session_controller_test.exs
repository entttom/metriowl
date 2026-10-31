defmodule ReviewRelayWeb.Auth.SessionControllerTest do
  # Sign-in, MFA step, throttles and logout (src/app/api/auth/{login,login/verify,logout,server/login,…}).
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.Fixtures.Auth

  alias ReviewRelay.Auth.{Passwords, Session}

  setup do
    server_admin = server_admin_fixture()
    tenant = TestTenants.a()
    user = user_fixture(tenant, %{email: "person@example.test", password_hash: Passwords.hash("correct-password-1")})
    %{tenant: tenant, user: user, server_admin: server_admin}
  end

  defp flash_error(conn), do: conn.assigns.flash |> Phoenix.Flash.get(:error) |> Map.get(:message)
  defp session(conn), do: get_session(conn, "rr_session")

  test "rejects unknown accounts and wrong passwords with the same answer", %{conn: conn} do
    unknown = post(conn, "/api/auth/login", %{email: "nobody@example.test", password: "whatever-123"})
    wrong = post(build_conn(), "/api/auth/login", %{email: "person@example.test", password: "wrong-password"})

    for response <- [unknown, wrong] do
      assert response.status == 303
      assert redirected_to(response, 303) == "/login"
      assert flash_error(response) in ["Anmeldedaten sind nicht korrekt.", "The sign-in credentials are incorrect."]
      refute session(response)
    end

    missing = post(build_conn(), "/api/auth/login", %{email: "person@example.test", password: ""})
    assert flash_error(missing) == "Bitte E-Mail-Adresse und Passwort eingeben."
  end

  test "signs in with email and password, audits and continues at return_to", %{conn: _conn, tenant: tenant, user: user} do
    conn =
      build_conn()
      |> init_test_session(%{"return_to" => "/reviews?x=1"})
      |> post("/api/auth/login", %{email: " Person@Example.test ", password: "correct-password-1"})

    assert redirected_to(conn, 303) == "/reviews?x=1"
    assert %{"scope" => "tenant", "user_id" => uid, "jti" => _} = session(conn)
    assert uid == user.id

    [entry] =
      ReviewRelay.Accounts.AuditLog
      |> Ash.read!(ReviewRelay.Tenancy.system_opts(tenant.id))
      |> Enum.filter(&(&1.event == "user.login"))

    assert entry.actor == "web:person@example.test"
    assert entry.detail =~ "email_directory"
    assert reload_user(tenant, user).last_login_at
  end

  test "10 failures block the account for 15 minutes (also for the right password)", %{conn: conn} do
    for _ <- 1..10,
        do: post(build_conn(), "/api/auth/login", %{email: "person@example.test", password: "wrong-password"})

    blocked = post(conn, "/api/auth/login", %{email: "person@example.test", password: "correct-password-1"})
    assert flash_error(blocked) == "Zu viele fehlgeschlagene Anmeldeversuche."
    refute session(blocked)
  end

  test "per-IP throttle answers with Retry-After and no-store", %{conn: _conn} do
    for i <- 1..30 do
      build_conn()
      |> put_req_header("x-forwarded-for", "203.0.113.90")
      |> post("/api/auth/login", %{email: "nobody#{i}@example.test", password: "wrong-password"})
    end

    blocked =
      build_conn()
      |> put_req_header("x-forwarded-for", "203.0.113.90")
      |> post("/api/auth/login", %{email: "person@example.test", password: "correct-password-1"})

    assert redirected_to(blocked, 303) == "/login"
    assert [retry] = get_resp_header(blocked, "retry-after")
    assert String.to_integer(retry) > 0
    assert get_resp_header(blocked, "cache-control") == ["no-store"]
    assert flash_error(blocked) == "Zu viele Anmeldeversuche von dieser Netzwerkadresse."
  end

  test "TOTP accounts get a pending login first; the code completes it", %{conn: conn, tenant: tenant, user: user} do
    {secret, [recovery | _]} = enable_totp!({:tenant, tenant.id, user.id})
    conn = post(conn, "/api/auth/login", %{email: "person@example.test", password: "correct-password-1"})
    assert redirected_to(conn, 303) == "/login/verify"
    refute session(conn)
    assert is_binary(get_session(conn, "rr_login_pending"))

    wrong = conn |> recycle() |> post("/api/auth/login/verify", %{mfaCode: "000000"})
    assert redirected_to(wrong, 303) == "/login/verify"
    assert flash_error(wrong) == "Der 2FA- oder Recovery-Code ist nicht korrekt."

    empty = conn |> recycle() |> post("/api/auth/login/verify", %{mfaCode: " "})
    assert flash_error(empty) == "Bitte einen gültigen 2FA- oder Recovery-Code eingeben."

    ok = conn |> recycle() |> post("/api/auth/login/verify", %{mfaCode: totp_code(secret)})
    assert redirected_to(ok, 303) == "/"
    assert %{"scope" => "tenant"} = session(ok)
    refute get_session(ok, "rr_login_pending")

    # A recovery code works too, once.
    again = post(build_conn(), "/api/auth/login", %{email: "person@example.test", password: "correct-password-1"})
    done = again |> recycle() |> post("/api/auth/login/verify", %{mfaCode: recovery})
    assert redirected_to(done, 303) == "/"
  end

  test "a pending login without cookie or after a password change has expired", %{
    conn: conn,
    tenant: tenant,
    user: user
  } do
    enable_totp!({:tenant, tenant.id, user.id})
    none = post(conn, "/api/auth/login/verify", %{mfaCode: "123456"})
    assert redirected_to(none, 303) == "/login"
    assert flash_error(none) == "Die Anmeldung ist abgelaufen. Bitte erneut anmelden."

    pending = post(build_conn(), "/api/auth/login", %{email: "person@example.test", password: "correct-password-1"})

    user
    |> reload_user_as(tenant)
    |> Ash.Changeset.for_update(:update_security, %{password_hash: Passwords.hash("changed-password-1")})
    |> Ash.update!(ReviewRelay.Tenancy.system_opts(tenant.id))

    expired = pending |> recycle() |> post("/api/auth/login/verify", %{mfaCode: "123456"})
    assert redirected_to(expired, 303) == "/login"
  end

  defp reload_user_as(user, tenant), do: reload_user(tenant, user)

  test "server administrators sign in (with MFA) and land on /server/tenants", %{server_admin: admin} do
    ok =
      post(build_conn(), "/api/auth/server/login", %{email: to_string(admin.email), password: TestTenants.password()})

    assert redirected_to(ok, 303) == "/server/tenants"
    assert %{"scope" => "server"} = session(ok)

    {secret, _} = enable_totp!({:server, admin.id})

    pending =
      post(build_conn(), "/api/auth/server/login", %{email: to_string(admin.email), password: TestTenants.password()})

    assert redirected_to(pending, 303) == "/server/login/verify"
    done = pending |> recycle() |> post("/api/auth/server/login/verify", %{mfaCode: totp_code(secret)})
    assert redirected_to(done, 303) == "/server/tenants"

    wrong = post(build_conn(), "/api/auth/server/login", %{email: to_string(admin.email), password: "nope-nope-nope"})
    assert redirected_to(wrong, 303) == "/server/login"
  end

  test "logout revokes the session server-side and clears the cookie", %{conn: _conn, tenant: tenant, user: user} do
    conn = log_in_user(build_conn(), tenant, user)
    session = get_session(conn, "rr_session")
    out = post(conn, "/api/auth/logout")
    assert redirected_to(out, 303) == "/login"
    assert :error = Session.verify(session)
    refute get_session(out, "rr_session")

    admin_conn = log_in_server_admin(build_conn(), server_admin_fixture())
    assert redirected_to(post(admin_conn, "/api/auth/logout"), 303) == "/server/login"
  end

  test "login bodies above 16 KB are rejected", %{conn: conn} do
    conn =
      conn
      |> put_req_header("content-type", "application/x-www-form-urlencoded")
      |> put_req_header("content-length", "20000")
      |> post("/api/auth/login", "email=a")

    assert conn.status == 413
  end
end
