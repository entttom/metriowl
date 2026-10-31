defmodule ReviewRelayWeb.Auth.PasskeyControllerTest do
  # JSON passkey endpoints (src/app/api/auth/passkey/*, server-passkey/*, security/passkeys/register/*).
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.Fixtures.Auth

  alias ReviewRelay.Fixtures.SoftAuthenticator, as: Soft

  @origin "http://www.example.com"

  setup do
    admin = server_admin_fixture()
    tenant = TestTenants.a()
    user = user_fixture(tenant, %{email: "passkey@example.test"})
    %{tenant: tenant, user: user, server_admin: admin}
  end

  defp json_post(conn, path, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post(path, Jason.encode!(body))
  end

  defp register_passkey(tenant, user) do
    auth = Soft.new()
    conn = log_in_user(build_conn(), tenant, user)
    options = json_post(conn, "/api/security/passkeys/register/options", %{password: TestTenants.password()})
    assert %{"options" => opts, "challengeId" => cid} = json_response(options, 200)
    assert get_resp_header(options, "cache-control") == ["no-store"]

    verified =
      json_post(conn, "/api/security/passkeys/register/verify", %{
        challengeId: cid,
        response: Soft.registration(auth, opts, @origin),
        deviceName: "Laptop"
      })

    assert %{"verified" => true, "id" => _} = json_response(verified, 200)
    auth
  end

  test "registration needs the password or a 2FA code and audits", %{tenant: tenant, user: user} do
    conn = log_in_user(build_conn(), tenant, user)
    denied = json_post(conn, "/api/security/passkeys/register/options", %{password: "wrong"})
    assert %{"error" => "Passwort oder gültiger TOTP-/Recovery-Code erforderlich."} = json_response(denied, 400)

    register_passkey(tenant, user)

    events =
      ReviewRelay.Accounts.AuditLog |> Ash.read!(ReviewRelay.Tenancy.system_opts(tenant.id)) |> Enum.map(& &1.event)

    assert "user.passkey_registered" in events

    unauthenticated = json_post(build_conn(), "/api/security/passkeys/register/options", %{password: "x"})
    assert json_response(unauthenticated, 401)
  end

  test "login options: unknown, passkey-less and known accounts get the same shape; ids stay opaque",
       %{tenant: tenant, user: user} do
    unknown = json_post(build_conn(), "/api/auth/passkey/options", %{email: "nobody@example.test"})
    no_passkey = json_post(build_conn(), "/api/auth/passkey/options", %{email: "passkey@example.test"})
    register_passkey(tenant, user)
    known = json_post(build_conn(), "/api/auth/passkey/options", %{email: "passkey@example.test"})

    for response <- [unknown, no_passkey, known] do
      body = json_response(response, 200)
      assert Map.keys(body) |> Enum.sort() == ["challengeId", "options"]
      assert [%{"type" => "public-key"}] = body["options"]["allowCredentials"]
      refute body["challengeId"] =~ tenant.id
      refute Jason.encode!(body) =~ user.id
    end

    bad = json_post(build_conn(), "/api/auth/passkey/options", %{email: "not-an-email"})
    assert %{"error" => _} = json_response(bad, 400)

    form = post(build_conn(), "/api/auth/passkey/options", %{email: "passkey@example.test"})
    assert json_response(form, 400)
  end

  test "login verify signs in with the passkey; tenant and user come only from the signed handle",
       %{tenant: tenant, user: user} do
    auth = register_passkey(tenant, user)

    options =
      json_post(build_conn(), "/api/auth/passkey/options", %{email: "passkey@example.test"}) |> json_response(200)

    conn =
      json_post(build_conn(), "/api/auth/passkey/verify", %{
        challengeId: options["challengeId"],
        tenantId: "ignored",
        userId: "ignored",
        response: Soft.assertion(auth, options["options"], @origin, 3)
      })

    assert %{"verified" => true, "redirect" => "/"} = json_response(conn, 200)
    assert %{"scope" => "tenant", "user_id" => uid} = get_session(conn, "rr_session")
    assert uid == user.id

    events = ReviewRelay.Accounts.AuditLog |> Ash.read!(ReviewRelay.Tenancy.system_opts(tenant.id))
    assert Enum.any?(events, &(&1.event == "user.passkey_login" and &1.actor == "passkey:#{user.username}"))

    decoy = json_post(build_conn(), "/api/auth/passkey/options", %{email: "nobody@example.test"}) |> json_response(200)

    fake =
      json_post(build_conn(), "/api/auth/passkey/verify", %{challengeId: decoy["challengeId"], response: %{"id" => "x"}})

    assert %{"error" => _} = json_response(fake, 400)
  end

  test "failed verifications count in the account throttle; a blocked account gets decoy options",
       %{tenant: tenant, user: user} do
    auth = register_passkey(tenant, user)

    for _ <- 1..10 do
      options =
        json_post(build_conn(), "/api/auth/passkey/options", %{email: "passkey@example.test"}) |> json_response(200)

      bad = Soft.assertion(auth, options["options"], "https://evil.example.test")
      json_post(build_conn(), "/api/auth/passkey/verify", %{challengeId: options["challengeId"], response: bad})
    end

    assert ReviewRelay.Auth.LoginThrottle.status("tenant:#{tenant.id}", user.id).blocked

    options =
      json_post(build_conn(), "/api/auth/passkey/options", %{email: "passkey@example.test"}) |> json_response(200)

    [%{"id" => id}] = options["options"]["allowCredentials"]
    refute id == Soft.credential_id(auth), "blocked account got real options"
  end

  test "server passkeys: register with step-up, sign in, decoys for unknown admins", %{server_admin: admin} do
    auth = Soft.new()
    conn = log_in_server_admin(build_conn(), admin)

    options =
      json_post(conn, "/api/server/security/passkeys/register/options", %{password: TestTenants.password()})
      |> json_response(200)

    verified =
      json_post(conn, "/api/server/security/passkeys/register/verify", %{
        challengeId: options["challengeId"],
        response: Soft.registration(auth, options["options"], @origin)
      })

    assert %{"verified" => true} = json_response(verified, 200)

    login =
      json_post(build_conn(), "/api/auth/server-passkey/options", %{email: to_string(admin.email)})
      |> json_response(200)

    done =
      json_post(build_conn(), "/api/auth/server-passkey/verify", %{
        challengeId: login["challengeId"],
        response: Soft.assertion(auth, login["options"], @origin)
      })

    assert %{"verified" => true, "redirect" => "/server/tenants"} = json_response(done, 200)
    assert %{"scope" => "server"} = get_session(done, "rr_session")

    unknown =
      json_post(build_conn(), "/api/auth/server-passkey/options", %{email: "ghost@example.test"}) |> json_response(200)

    assert [%{"transports" => ["internal", "hybrid"]}] = unknown["options"]["allowCredentials"]

    tenant_user = log_in_user(build_conn(), TestTenants.a(), TestTenants.admin(TestTenants.a()))
    assert json_response(json_post(tenant_user, "/api/server/security/passkeys/register/options", %{}), 401)
  end

  test "request-counted IP bucket on passkey options" do
    for _ <- 1..60 do
      build_conn()
      |> put_req_header("x-forwarded-for", "203.0.113.99")
      |> json_post("/api/auth/passkey/options", %{email: "nobody@example.test"})
    end

    blocked =
      build_conn()
      |> put_req_header("x-forwarded-for", "203.0.113.99")
      |> json_post("/api/auth/passkey/options", %{email: "nobody@example.test"})

    assert %{"retryAfterSeconds" => seconds} = json_response(blocked, 429)
    assert seconds > 0
    assert get_resp_header(blocked, "retry-after") == [to_string(seconds)]
  end
end
