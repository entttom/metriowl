defmodule ReviewRelayWeb.Auth.WebSecurityTest do
  # Port of the auth checks in src/scripts/web-security-test.ts (CSRF on login, CSP, auth cookies, flash feedback,
  # OIDC error hygiene and indistinguishable SSO start).
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.Fixtures.Auth

  alias ReviewRelay.Auth.OIDC
  alias ReviewRelayWeb.{AuthCookies, SessionConfig}

  @issuer "https://idp.example.test"

  setup do
    server_admin_fixture()
    OIDC.invalidate_domain_cache()

    on_exit(fn ->
      Application.put_env(:reviewrelay, :secure_cookies, false)
      OIDC.invalidate_domain_cache()
    end)

    :ok
  end

  defp cookie(conn, name) do
    conn |> get_resp_header("set-cookie") |> Enum.find("", &String.starts_with?(&1, name <> "="))
  end

  test "web-security-test: cross-site POST to /api/auth/login is a 403 JSON error (login CSRF)" do
    conn =
      build_conn()
      |> put_req_header("sec-fetch-site", "cross-site")
      |> post("/api/auth/login", %{email: "a@b.test", password: "x"})

    assert conn.status == 403
    assert %{"error" => error} = Jason.decode!(conn.resp_body)
    assert is_binary(error)

    foreign =
      build_conn()
      |> put_req_header("origin", "https://evil.example")
      |> post("/api/auth/logout")

    assert foreign.status == 403
  end

  test "web-security-test: pages get the nonce CSP, auth API answers do not" do
    page = get(build_conn(), "/login")
    assert [csp] = get_resp_header(page, "content-security-policy")
    assert csp =~ ~r/script-src 'self' 'nonce-[^']+' 'strict-dynamic'/

    api = post(build_conn(), "/api/auth/passkey/options", %{})
    assert [api_csp] = get_resp_header(api, "content-security-policy")
    refute api_csp =~ "nonce-"
  end

  test "web-security-test: __Host- session cookie over HTTPS, plain name on HTTP" do
    tenant = TestTenants.a()
    user = user_fixture(tenant, %{email: "cookie@example.test"})
    assert user

    Application.put_env(:reviewrelay, :secure_cookies, true)
    assert SessionConfig.options()[:key] == "__Host-reviewrelay_session"
    secure = post(build_conn(), "/api/auth/login", %{email: "cookie@example.test", password: TestTenants.password()})
    host_cookie = cookie(secure, "__Host-reviewrelay_session")
    assert host_cookie =~ ~r/; secure/i
    assert host_cookie =~ ~r/; path=\/(;|$)/i
    assert host_cookie =~ ~r/HttpOnly/i
    assert host_cookie =~ ~r/SameSite=Lax/i
    refute host_cookie =~ ~r/domain=/i

    Application.put_env(:reviewrelay, :secure_cookies, false)
    plain = post(build_conn(), "/api/auth/login", %{email: "cookie@example.test", password: TestTenants.password()})
    plain_cookie = cookie(plain, "reviewrelay_session")
    assert plain_cookie != ""
    refute plain_cookie =~ ~r/; secure/i
    assert plain_cookie =~ ~r/HttpOnly/i
  end

  test "web-security-test: the pending login is dropped when the session starts" do
    tenant = TestTenants.a()
    user = user_fixture(tenant, %{email: "pending@example.test"})
    {secret, _} = enable_totp!({:tenant, tenant.id, user.id})
    pending = post(build_conn(), "/api/auth/login", %{email: "pending@example.test", password: TestTenants.password()})
    assert get_session(pending, AuthCookies.pending_key())
    done = pending |> recycle() |> post("/api/auth/login/verify", %{mfaCode: totp_code(secret)})
    refute get_session(done, AuthCookies.pending_key())
    assert get_session(done, "rr_session")
  end

  test "web-security-test: OIDC state cookie name and path per scheme" do
    Application.put_env(:reviewrelay, :secure_cookies, true)

    https =
      Plug.Conn.put_private(build_conn(), :phoenix_endpoint, ReviewRelayWeb.Endpoint)
      |> AuthCookies.put_oidc_state("s1")

    https_cookie = https.resp_cookies["__Host-reviewrelay_oidc_state"]
    assert https_cookie.path == "/" and https_cookie.secure
    assert https.resp_cookies["reviewrelay_oidc_state"].max_age == 0, "legacy cookie is not expired over HTTPS"

    Application.put_env(:reviewrelay, :secure_cookies, false)
    http = AuthCookies.put_oidc_state(build_conn(), "s1")
    assert http.resp_cookies["reviewrelay_oidc_state"].path == "/api/auth/oidc"
    refute http.resp_cookies["reviewrelay_oidc_state"][:secure]
  end

  test "web-security-test: feedback travels in the flash, never in the redirect URL" do
    conn = post(build_conn(), "/api/auth/login", %{email: "nobody@example.test", password: "x-x-x-x-x-x"})
    assert get_resp_header(conn, "location") == ["/login"]
    assert Phoenix.Flash.get(conn.assigns.flash, :error)
  end

  test "web-security-test: OIDC provider error text is never echoed" do
    evil = "Your account is locked, call +1-555-0100 now"

    conn =
      get(build_conn(), "/api/auth/oidc/callback", %{
        "tenant" => "tenant-a",
        "error" => "access_denied",
        "error_description" => evil
      })

    assert redirected_to(conn, 303) == "/login"
    flash = Phoenix.Flash.get(conn.assigns.flash, :error)
    assert flash.message
    text = inspect(flash) <> Enum.join(get_resp_header(conn, "location"))
    refute text =~ "555"
    refute text =~ "access_denied"
  end

  test "web-security-test: OIDC start outcomes are indistinguishable (ambiguous, unknown, no auto-provisioning)" do
    a = TestTenants.a()
    b = TestTenants.b()

    configure = fn tenant, attrs ->
      {:ok, _} =
        OIDC.save_settings(
          actor(tenant, TestTenants.admin(tenant)),
          Map.merge(%{enabled: true, issuer: @issuer, client_id: "rr"}, attrs)
        )
    end

    start = fn email ->
      conn = get(build_conn(), "/api/auth/oidc/start", %{"email" => email})
      {conn.status, get_resp_header(conn, "location"), Phoenix.Flash.get(conn.assigns.flash, :error)}
    end

    configure.(a, %{auto_provision: true, allowed_domains: "corp.example"})
    configure.(b, %{auto_provision: true, allowed_domains: "corp.example"})
    ambiguous = start.("new.person@corp.example")
    unknown = start.("someone@nowhere.example")

    configure.(a, %{auto_provision: false, allowed_domains: "solo.example"})
    configure.(b, %{auto_provision: false, allowed_domains: "other.example"})
    no_auto = start.("new.person@solo.example")

    assert {303, ["/login"], _} = ambiguous
    assert ambiguous == unknown
    assert unknown == no_auto
  end

  test "web-security-test: OIDC start hands off with an HTML page and binds the state cookie" do
    a = TestTenants.a()

    {:ok, _} =
      OIDC.save_settings(actor(a, TestTenants.admin(a)), %{
        enabled: true,
        issuer: @issuer,
        client_id: "rr",
        auto_provision: true,
        allowed_domains: "corp.example"
      })

    Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
      Req.Test.json(conn, %{
        "issuer" => @issuer,
        "authorization_endpoint" => @issuer <> "/authorize",
        "token_endpoint" => @issuer <> "/token",
        "jwks_uri" => @issuer <> "/jwks"
      })
    end)

    conn = get(build_conn(), "/api/auth/oidc/start", %{"email" => "new.person@corp.example"})
    assert conn.status == 200
    assert conn.resp_body =~ ~s(<meta http-equiv="refresh" content="0;url=https://idp.example.test/authorize?)
    assert get_resp_header(conn, "cache-control") == ["no-store"]
    state = conn.resp_cookies["reviewrelay_oidc_state"].value
    assert conn.resp_body =~ "state=#{state}"

    mismatch =
      get(recycle(conn), "/api/auth/oidc/callback", %{"tenant" => "tenant-a", "state" => "other", "code" => "c"})

    assert redirected_to(mismatch, 303) == "/login"

    assert Phoenix.Flash.get(mismatch.assigns.flash, :error).message in [
             "Ungültige SSO-Antwort.",
             "Invalid SSO response."
           ]
  end
end
