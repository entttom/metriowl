defmodule ReviewRelayWeb.Auth.SecurityControllerTest do
  # src/app/api/security/{password,sessions,totp}/route.ts for tenant users and server administrators.
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.Fixtures.Auth

  alias ReviewRelay.Auth.{Passwords, Session, TOTP}

  setup do
    server_admin_fixture()
    tenant = TestTenants.a()
    user = user_fixture(tenant, %{password_hash: Passwords.hash("old-password-123")})
    %{tenant: tenant, user: user}
  end

  defp flash(conn, kind), do: conn.assigns.flash |> Phoenix.Flash.get(kind) |> Map.get(:message)

  test "password change re-issues this session and ends the others", %{tenant: tenant, user: user} do
    conn = log_in_user(build_conn(), tenant, user)
    other = Session.new_tenant_session(tenant.id, user.id)
    current = get_session(conn, "rr_session")

    bad =
      post(conn, "/api/security/password", %{
        currentPassword: "old-password-123",
        newPassword: "x",
        confirmPassword: "x"
      })

    assert redirected_to(bad, 303) == "/security"
    assert flash(bad, :error) == "Das neue Passwort ist zu kurz."

    ok =
      post(conn, "/api/security/password", %{
        currentPassword: "old-password-123",
        newPassword: "new-password-456",
        confirmPassword: "new-password-456"
      })

    assert redirected_to(ok, 303) == "/security"
    assert flash(ok, :info) =~ "Passwort wurde geändert"
    renewed = get_session(ok, "rr_session")
    refute renewed["jti"] == current["jti"]
    assert {:ok, _} = Session.verify(renewed)
    assert :error = Session.verify(other)
    assert Passwords.verify("new-password-456", reload_user(tenant, user).password_hash)

    events =
      ReviewRelay.Accounts.AuditLog |> Ash.read!(ReviewRelay.Tenancy.system_opts(tenant.id)) |> Enum.map(& &1.event)

    assert "user.password_changed" in events
  end

  test "sign out others keeps this browser; sign out everywhere ends it", %{tenant: tenant, user: user} do
    conn = log_in_user(build_conn(), tenant, user)
    other = Session.new_tenant_session(tenant.id, user.id)
    Process.sleep(2)

    others = post(conn, "/api/security/sessions", %{action: "others"})
    assert redirected_to(others, 303) == "/security"
    assert :error = Session.verify(other)
    assert {:ok, _} = Session.verify(get_session(others, "rr_session"))

    all = post(recycle(others), "/api/security/sessions", %{action: "all"})
    assert redirected_to(all, 303) == "/login"
    refute get_session(all, "rr_session")
    assert flash(all, :info) == "Du wurdest auf allen Geräten abgemeldet."

    unknown = post(log_in_user(build_conn(), tenant, user), "/api/security/sessions", %{action: "x"})
    assert flash(unknown, :error) == "Unbekannte Sitzungsaktion."
  end

  test "TOTP start needs the password; confirm and disable rotate the session", %{tenant: tenant, user: user} do
    conn = log_in_user(build_conn(), tenant, user)
    denied = post(conn, "/api/security/totp", %{action: "start", password: "wrong"})
    assert flash(denied, :error) == "Zur Einrichtung von 2FA ist das aktuelle Passwort erforderlich."

    started = post(conn, "/api/security/totp", %{action: "start", password: "old-password-123"})
    assert flash(started, :info) =~ "2FA-Einrichtung wurde gestartet"
    %{secret: secret} = TOTP.pending({:tenant, tenant.id, user.id})

    wrong = post(conn, "/api/security/totp", %{action: "confirm", code: "000000"})
    assert flash(wrong, :error) == "Der TOTP-Code ist nicht korrekt."

    confirmed = post(conn, "/api/security/totp", %{action: "confirm", code: totp_code(secret, -1)})
    assert flash(confirmed, :info) =~ "TOTP-2FA wurde aktiviert"
    assert reload_user(tenant, user).totp_enabled
    session = get_session(confirmed, "rr_session")
    assert {:ok, _} = Session.verify(session)

    disabled = post(recycle(confirmed), "/api/security/totp", %{action: "disable", password: "old-password-123"})
    assert flash(disabled, :info) =~ "deaktiviert"
    refute reload_user(tenant, user).totp_enabled
  end

  test "server administrators use the same endpoints with server rules" do
    admin = server_admin_fixture(%{password_hash: Passwords.hash("server-password-1")})
    conn = log_in_server_admin(build_conn(), admin)

    short =
      post(conn, "/api/security/password", %{
        currentPassword: "server-password-1",
        newPassword: "eleven-char",
        confirmPassword: "eleven-char"
      })

    assert redirected_to(short, 303) == "/server/security"
    assert flash(short, :error) == "Das neue Passwort ist zu kurz."

    ok =
      post(conn, "/api/security/password", %{
        currentPassword: "server-password-1",
        newPassword: "server-password-2",
        confirmPassword: "server-password-2"
      })

    assert flash(ok, :info) =~ "Passwort wurde geändert"

    all = post(recycle(ok), "/api/security/sessions", %{action: "all"})
    assert redirected_to(all, 303) == "/server/login"
  end

  test "requires a session", %{conn: conn} do
    assert post(conn, "/api/security/password", %{}).status == 401
  end
end
