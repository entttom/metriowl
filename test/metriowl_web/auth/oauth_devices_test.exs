defmodule MetriOwlWeb.Auth.OAuthDevicesTest do
  @moduledoc """
  Device sessions of the MetriOwl apps (`add-mobile-app-foundation`, spec `mobile/device-sign-in` and the device parts
  of `api/rest-v1`): sign-in through the browser with the fixed app clients, the confirmation page, tokens bound to
  the REST API, rights from the role without manage, lifetime, immediate end, the workspace switch, the device lists
  and their API, the audit trail, and attempts across two tenants.
  """
  use MetriOwlWeb.ConnCase, async: false

  require Ash.Query

  import Phoenix.LiveViewTest
  import MetriOwl.Fixtures.AuthDevices
  import MetriOwl.PublicFixtures

  alias MetriOwl.Auth.OAuth
  alias MetriOwl.Auth.OAuth.{Config, Devices}
  alias MetriOwl.Fixtures.Auth, as: AuthFixtures

  setup do
    tenant = TestTenants.a()
    other = TestTenants.b()

    %{
      tenant: tenant,
      other: other,
      admin: user_fixture(tenant, role: "admin"),
      editor: user_fixture(tenant, role: "editor"),
      viewer: user_fixture(tenant, role: "viewer"),
      other_admin: user_fixture(other, role: "admin")
    }
  end

  defp authorize(conn, query), do: get(conn, "/oauth/authorize?" <> URI.encode_query(query))

  defp request_id(conn) do
    "/oauth/consent?request=" <> id = redirected_to(conn)
    id
  end

  defp form_post(path, params) do
    build_conn()
    |> put_req_header("content-type", "application/x-www-form-urlencoded")
    |> post(path, URI.encode_query(params))
  end

  defp api(token), do: build_conn() |> device_headers(token)

  defp grant_rows(tenant, user) do
    MetriOwl.Repo.query!(
      "SELECT kind, revoked_at IS NOT NULL, revoked_reason, absolute_expires_at FROM oauth_grants WHERE tenant_id = $1 AND user_id = $2",
      [tenant.id, user.id]
    ).rows
  end

  # ------------------------------------------------------------------------------------------- sign-in

  describe "sign-in through the browser" do
    test "confirm, exchange the code, and the device is listed", %{tenant: t, editor: editor} do
      {verifier, challenge} = pkce()
      conn = log_in_user(build_conn(), t, editor)
      id = conn |> authorize(authorize_query(challenge, name: "Toms iPhone")) |> request_id()

      {:ok, view, html} = live(conn, "/oauth/consent?request=#{id}")
      assert html =~ "Toms iPhone"
      refute html =~ "scopes[]"

      assert {:error, {:redirect, %{to: url}}} = view |> element("#oauth-consent-form") |> render_submit(%{})
      assert String.starts_with?(url, redirect_uri())

      body =
        form_post("/api/oauth/token", %{
          grant_type: "authorization_code",
          code: code_from(url),
          code_verifier: verifier,
          client_id: "metriowl-ios",
          redirect_uri: redirect_uri()
        })
        |> json_response(200)

      assert "mo_app_at_" <> _ = body["access_token"]
      assert "mo_app_rt_" <> _ = body["refresh_token"]

      assert [%{name: "Toms iPhone", platform: "ios", app_version: "1.0.0"}] =
               Devices.list(MetriOwl.Fixtures.actor(t, editor))

      assert [["device", false, nil, nil]] = grant_rows(t, editor)
    end

    test "without PKCE S256 no code is issued", %{tenant: t, editor: editor} do
      {_verifier, challenge} = pkce()
      conn = log_in_user(build_conn(), t, editor)

      for query <- [
            Map.delete(authorize_query(challenge), "code_challenge"),
            Map.put(authorize_query(challenge), "code_challenge_method", "plain")
          ] do
        conn = authorize(conn, query)
        location = redirected_to(conn)
        assert String.starts_with?(location, redirect_uri())
        assert URI.decode_query(URI.parse(location).query)["error"] == "invalid_request"
      end

      assert MetriOwl.Repo.query!("SELECT count(*) FROM oauth_authorization_requests WHERE kind = 'device'").rows ==
               [[0]]
    end

    test "a code works once and not after 60 seconds", %{tenant: t, editor: editor} do
      {verifier, challenge} = pkce()
      {:consent, id} = OAuth.start_authorization(authorize_query(challenge), "198.51.100.1")
      {actor, session} = AuthFixtures.session_actor(t, editor)
      {:ok, url} = OAuth.approve(id, actor, session, %{}, "198.51.100.1")

      params = %{
        "grant_type" => "authorization_code",
        "code" => code_from(url),
        "code_verifier" => verifier,
        "client_id" => "metriowl-ios",
        "redirect_uri" => redirect_uri()
      }

      assert {:ok, _} = OAuth.exchange_code(params, nil)
      assert {:error, %{code: "invalid_grant"}} = OAuth.exchange_code(params, nil)

      # A second sign-in whose code is older than 60 seconds.
      {verifier, challenge} = pkce()
      {:consent, id} = OAuth.start_authorization(authorize_query(challenge), "198.51.100.1")
      {:ok, url} = OAuth.approve(id, actor, session, %{}, "198.51.100.1")
      MetriOwl.Repo.query!("UPDATE oauth_authorization_codes SET expires_at = expires_at - interval '61 seconds'")

      assert {:error, %{code: "invalid_grant"}} =
               OAuth.exchange_code(%{params | "code" => code_from(url), "code_verifier" => verifier}, nil)

      # The first exchange ended the first session (code reuse); no session came from the late code.
      assert Devices.list(MetriOwl.Fixtures.actor(t, editor)) == []
    end

    test "markup in the device name is shown as text", %{tenant: t, editor: editor} do
      {_verifier, challenge} = pkce()
      conn = log_in_user(build_conn(), t, editor)
      name = "<img src=x onerror=alert(1)>Phone"
      id = conn |> authorize(authorize_query(challenge, name: name)) |> request_id()

      {:ok, view, html} = live(conn, "/oauth/consent?request=#{id}")
      refute html =~ "<img src=x"
      assert view |> element("#oauth-device-name") |> render() =~ "&lt;img src=x onerror=alert(1)&gt;Phone"
    end

    test "declining sends access_denied and lists nothing", %{tenant: t, editor: editor} do
      {_verifier, challenge} = pkce()
      conn = log_in_user(build_conn(), t, editor)
      id = conn |> authorize(authorize_query(challenge)) |> request_id()
      {:ok, view, _html} = live(conn, "/oauth/consent?request=#{id}")

      assert {:error, {:redirect, %{to: url}}} = view |> element("#oauth-deny") |> render_click()
      assert URI.decode_query(URI.parse(url).query)["error"] == "access_denied"
      assert Devices.list(MetriOwl.Fixtures.actor(t, editor)) == []
    end

    test "an older sign-in confirms with the password first", %{tenant: t, editor: editor} do
      {_verifier, challenge} = pkce()
      session = MetriOwl.Auth.Session.new_tenant_session(t.id, editor.id)
      old = Map.put(session, "iat", System.system_time(:millisecond) - 11 * 60_000)

      conn =
        build_conn()
        |> init_test_session(%{})
        |> put_session("mo_session", old)
        |> put_session(:live_socket_id, MetriOwl.Auth.Session.live_socket_id(old))

      id = conn |> authorize(authorize_query(challenge)) |> request_id()
      {:ok, view, html} = live(conn, "/oauth/consent?request=#{id}")
      assert html =~ "stepUpPassword"

      view |> form("#oauth-consent-form", %{}) |> render_submit()
      assert Devices.list(MetriOwl.Fixtures.actor(t, editor)) == []

      assert {:error, {:redirect, %{to: url}}} =
               view |> form("#oauth-consent-form", %{stepUpPassword: TestTenants.password()}) |> render_submit()

      assert code_from(url)
    end

    test "phone and tablet stay signed in side by side; the eleventh device is refused", %{tenant: t, editor: editor} do
      phone = sign_in_device(t, editor, name: "Phone")
      tablet = sign_in_device(t, editor, name: "Tablet", platform: "android", client_id: "metriowl-android")

      assert api(phone.access_token) |> get("/api/v1/devices/self") |> json_response(200)
      assert api(tablet.access_token) |> get("/api/v1/devices/self") |> json_response(200)

      assert ["Phone", "Tablet"] =
               Devices.list(MetriOwl.Fixtures.actor(t, editor)) |> Enum.map(& &1.name) |> Enum.sort()

      for n <- 3..10, do: sign_in_device(t, editor, name: "Device #{n}")

      {_verifier, challenge} = pkce()
      conn = log_in_user(build_conn(), t, editor)
      id = conn |> authorize(authorize_query(challenge, name: "Eleven")) |> request_id()
      {:ok, view, html} = live(conn, "/oauth/consent?request=#{id}")
      assert html =~ "oauth-device-limit"
      refute has_element?(view, "#oauth-approve")

      {actor, session} = AuthFixtures.session_actor(t, editor)
      assert {:error, _} = OAuth.approve(id, actor, session, %{}, nil)
      assert length(Devices.list(MetriOwl.Fixtures.actor(t, editor))) == 10
    end

    test "confirmations at the same moment cannot pass the limit of ten devices", %{tenant: t, editor: editor} do
      for n <- 1..9, do: sign_in_device(t, editor, name: "Device #{n}")
      {actor, session} = AuthFixtures.session_actor(t, editor)

      ids =
        for n <- 1..4 do
          {_verifier, challenge} = pkce()
          {:consent, id} = OAuth.start_authorization(authorize_query(challenge, name: "Racer #{n}"), "198.51.100.1")
          id
        end

      results =
        ids
        |> Enum.map(&Task.async(fn -> OAuth.approve(&1, actor, session, %{}, "198.51.100.1") end))
        |> Task.await_many(30_000)

      assert Enum.count(results, &match?({:ok, _}, &1)) == 1
      assert Enum.count(results, &match?({:error, %MetriOwl.UserError{}}, &1)) == 3

      assert MetriOwl.Repo.query!(
               """
               SELECT count(*) FROM oauth_devices d JOIN oauth_grants g ON g.id = d.grant_id
                WHERE d.tenant_id = $1 AND d.user_id = $2 AND g.revoked_at IS NULL
               """,
               [t.id, editor.id]
             ).rows == [[10]]
    end

    test "the sign-in in the app's browser keeps the login throttle", %{tenant: t} do
      user =
        user_fixture(t, %{
          email: "phone-person@example.test",
          password_hash: MetriOwl.Auth.Passwords.hash("correct-password-1")
        })

      {_verifier, challenge} = pkce()
      assert build_conn() |> authorize(authorize_query(challenge)) |> redirected_to() =~ "login"

      # The same sign-in and throttle as the web: after 10 failures even the right password is refused.
      for _ <- 1..10,
          do: post(build_conn(), "/api/auth/login", %{email: "phone-person@example.test", password: "wrong-password"})

      blocked =
        post(build_conn(), "/api/auth/login", %{email: "phone-person@example.test", password: "correct-password-1"})

      refute get_session(blocked, "mo_session")
      assert Devices.list(MetriOwl.Fixtures.actor(t, user)) == []
    end
  end

  describe "only the fixed apps" do
    test "a dynamically registered client asking for the REST API gets an error page", %{tenant: t, editor: editor} do
      client_id =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/oauth/register",
          Jason.encode!(%{redirect_uris: ["https://claude.ai/api/mcp/auth_callback"], client_name: "Claude"})
        )
        |> json_response(201)
        |> Map.fetch!("client_id")

      {_verifier, challenge} = pkce()

      query =
        challenge
        |> authorize_query()
        |> Map.merge(%{"client_id" => client_id, "redirect_uri" => "https://claude.ai/api/mcp/auth_callback"})

      conn = log_in_user(build_conn(), t, editor) |> authorize(query)
      # The error page, never the app's or client's address.
      assert redirected_to(conn, 303) == "/oauth/consent"
    end

    test "an app client with another redirect address is never redirected", %{tenant: t, editor: editor} do
      {_verifier, challenge} = pkce()
      query = Map.put(authorize_query(challenge), "redirect_uri", "com.evil.app:/oauth/callback")
      conn = log_in_user(build_conn(), t, editor) |> authorize(query)
      # The error page, never the app's or client's address.
      assert redirected_to(conn, 303) == "/oauth/consent"
    end

    test "an app client cannot ask for the MCP resource", %{tenant: t, editor: editor} do
      {_verifier, challenge} = pkce()
      query = Map.put(authorize_query(challenge), "resource", Config.resource())
      conn = log_in_user(build_conn(), t, editor) |> authorize(query)
      # The error page, never the app's or client's address.
      assert redirected_to(conn, 303) == "/oauth/consent"
    end

    test "extra app clients come from the configuration" do
      old = Application.get_env(:metriowl, MetriOwl.Auth.OAuth, [])

      Application.put_env(
        :metriowl,
        MetriOwl.Auth.OAuth,
        Keyword.put(old, :app_clients, [{"metriowl-beta", "com.metriowl.beta:/cb"}])
      )

      on_exit(fn -> Application.put_env(:metriowl, MetriOwl.Auth.OAuth, old) end)

      ids = Enum.map(Config.app_clients(), &elem(&1, 0))
      assert "metriowl-beta" in ids and "metriowl-ios" in ids
    end

    test "an extra app client with its own URL scheme gets the answer after signing in and after declining",
         %{tenant: t, editor: editor} do
      old = Application.get_env(:metriowl, MetriOwl.Auth.OAuth, [])

      Application.put_env(
        :metriowl,
        MetriOwl.Auth.OAuth,
        Keyword.put(old, :app_clients, [{"metriowl-beta", "com.metriowl.beta:/cb"}])
      )

      on_exit(fn -> Application.put_env(:metriowl, MetriOwl.Auth.OAuth, old) end)
      assert Config.app_redirect_schemes() == ["com.metriowl.app", "com.metriowl.beta"]

      conn = log_in_user(build_conn(), t, editor)

      consent = fn ->
        {_verifier, challenge} = pkce()

        query =
          authorize_query(challenge, client_id: "metriowl-beta", extra: %{"redirect_uri" => "com.metriowl.beta:/cb"})

        id = conn |> authorize(query) |> request_id()
        {:ok, view, _html} = live(conn, "/oauth/consent?request=#{id}")
        view
      end

      assert {:error, {:redirect, %{to: "com.metriowl.beta:/cb?" <> approved}}} =
               consent.() |> element("#oauth-consent-form") |> render_submit(%{})

      assert "mo_app_ac_" <> _ = URI.decode_query(approved)["code"]

      assert {:error, {:redirect, %{to: "com.metriowl.beta:/cb?" <> declined}}} =
               consent.() |> element("#oauth-deny") |> render_click()

      assert URI.decode_query(declined)["error"] == "access_denied"
    end
  end

  # ------------------------------------------------------------------------------------------- REST API

  describe "REST API with a device token" do
    test "no tenant header needed; another tenant's header is a 401", %{tenant: t, other: other, editor: editor} do
      %{access_token: token} = sign_in_device(t, editor)

      assert api(token) |> get("/api/v1/reviews") |> json_response(200)

      assert api(token)
             |> put_req_header("x-metriowl-tenant", to_string(t.slug))
             |> get("/api/v1/reviews")
             |> json_response(200)

      assert api(token)
             |> put_req_header("x-metriowl-tenant", to_string(other.slug))
             |> get("/api/v1/reviews")
             |> json_response(401)
    end

    test "the device token is refused at /api/mcp", %{tenant: t, admin: admin} do
      :ok = OAuth.set_enabled(MetriOwl.Fixtures.actor(t, admin), true, nil)
      %{access_token: token} = sign_in_device(t, admin)

      conn =
        api(token)
        |> put_req_header("content-type", "application/json")
        |> post("/api/mcp", Jason.encode!(%{jsonrpc: "2.0", id: 1, method: "tools/list"}))

      assert conn.status == 401
    end

    test "a request keeps the address the session was last used from", %{tenant: t, editor: editor} do
      %{access_token: token} = sign_in_device(t, editor)

      used = fn ->
        MetriOwl.Repo.query!(
          "SELECT last_used_ip, last_used_at FROM oauth_grants WHERE tenant_id = $1 AND user_id = $2",
          [t.id, editor.id]
        ).rows
      end

      assert [["198.51.100.20", _]] = used.()

      # Long enough ago for the next request to note the use again.
      MetriOwl.Repo.query!(
        "UPDATE oauth_grants SET last_used_at = last_used_at - interval '1 day' WHERE tenant_id = $1",
        [t.id]
      )

      [[_, before]] = used.()
      assert api(token) |> get("/api/v1/devices/self") |> json_response(200)
      assert [["198.51.100.20", later]] = used.()
      assert NaiveDateTime.compare(later, before) == :gt
    end

    # The random part of an API token is base64url and may begin like the prefix of a device or AI-app token.
    test "an API token that starts like another kind of token still works at REST and /api/mcp",
         %{tenant: t, admin: admin} do
      open_matrix!(t)

      for start <- ["app_at_", "mcp_at_"] do
        raw = "mo_" <> start <> MetriOwl.Crypto.random_token(32)

        api_token(t, admin, ["reviews:read", "analytics:read"], %{
          token_hash: MetriOwl.Crypto.sha256_hex(raw),
          token_prefix: String.slice(raw, 0, 12)
        })

        assert build_conn() |> api_headers(t, raw) |> get("/api/v1/reviews") |> json_response(200)

        body =
          build_conn()
          |> api_headers(t, raw)
          |> put_req_header("content-type", "application/json")
          |> post("/api/mcp", Jason.encode!(%{jsonrpc: "2.0", id: 1, method: "tools/list"}))
          |> json_response(200)

        assert is_list(body["result"]["tools"])
      end
    end

    test "permissions/me lists every manage permission with the reason device_session", %{tenant: t, admin: admin} do
      %{access_token: token} = sign_in_device(t, admin)
      body = api(token) |> get("/api/v1/permissions/me?locale=de") |> json_response(200)
      data = body["data"]

      manage = Enum.filter(MetriOwl.Auth.Permissions.names(), &MetriOwl.Auth.Permissions.manage?/1)
      missing = Map.new(data["missing"], &{&1["permission"], &1["reason"]})

      for name <- manage, do: assert(missing[name] == "device_session")
      assert "sales:financial" in data["effective"]
      assert "support:write" in data["effective"]
      refute data["confirmed"]
    end

    test "without financial access no sales:financial", %{tenant: t, editor: editor} do
      %{actor: actor} = sign_in_device(t, editor)
      refute "sales:financial" in actor.scopes
      assert actor.denied["sales:financial"] == :financial_access
    end

    test "limits count per device: the phone at its limit, the tablet goes on", %{tenant: t, editor: editor} do
      previous = Application.get_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit)
      Application.put_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit, credential: 2, ip: 1000)
      # Restore the test limits of config/test.exs; deleting them would leave the real limits for later tests.
      on_exit(fn -> Application.put_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit, previous) end)

      phone = sign_in_device(t, editor, name: "Phone")
      tablet = sign_in_device(t, editor, name: "Tablet")

      for _ <- 1..2, do: assert(api(phone.access_token) |> get("/api/v1/reviews") |> json_response(200))
      conn = api(phone.access_token) |> get("/api/v1/reviews")
      assert conn.status == 429
      assert get_resp_header(conn, "retry-after") != []

      assert api(tablet.access_token) |> get("/api/v1/reviews") |> json_response(200)
    end

    # Reports every lookup of the device behind a token (the query of `OAuth.device_id_for_token/1`) to the test.
    defp watch_device_lookups do
      test = self()
      handler = "device-lookups-#{System.unique_integer([:positive])}"

      :telemetry.attach(
        handler,
        [:metri_owl, :repo, :query],
        fn _event, _measurements, %{query: query}, _config ->
          if query =~ "JOIN oauth_devices d ON d.grant_id = t.grant_id", do: send(test, :device_lookup)
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)
    end

    test "the device behind a token is looked up once, not for every request", %{tenant: t, editor: editor} do
      %{access_token: token, device_id: device_id} = sign_in_device(t, editor)
      watch_device_lookups()

      for _ <- 1..3, do: assert(api(token) |> get("/api/v1/reviews") |> json_response(200))
      assert OAuth.device_id_for_token(token) == device_id

      assert_received :device_lookup
      refute_received :device_lookup
    end

    test "an address over its limit causes no lookup for invented device tokens" do
      previous = Application.get_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit)
      Application.put_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit, ip: 1, credential: 1000)
      on_exit(fn -> Application.put_env(:metriowl, MetriOwlWeb.Plugs.MachineRateLimit, previous) end)
      watch_device_lookups()

      request = fn ->
        ("mo_app_at_" <> MetriOwl.Crypto.random_token(32))
        |> api()
        |> put_req_header("x-forwarded-for", "203.0.113.77")
        |> get("/api/v1/reviews")
      end

      assert request.().status == 401
      for _ <- 1..3, do: assert(request.().status == 429)

      assert_received :device_lookup
      refute_received :device_lookup
    end
  end

  # ------------------------------------------------------------------------------------------- lifetime and end

  describe "lifetime" do
    test "the refresh slides 90 days without an absolute limit", %{tenant: t, editor: editor} do
      %{refresh_token: refresh} = sign_in_device(t, editor)

      # Used every 89 days for over a year: the session stays.
      Enum.reduce(1..5, refresh, fn _, refresh ->
        MetriOwl.Repo.query!(
          "UPDATE oauth_grants SET refresh_expires_at = (now() AT TIME ZONE 'utc') + interval '1 day', created_at = created_at - interval '89 days' WHERE kind = 'device'"
        )

        {:ok, body} =
          OAuth.refresh(
            %{"grant_type" => "refresh_token", "refresh_token" => refresh, "client_id" => "metriowl-ios"},
            nil
          )

        [[expires]] =
          MetriOwl.Repo.query!("SELECT refresh_expires_at FROM oauth_grants WHERE kind = 'device'").rows

        assert NaiveDateTime.diff(expires, NaiveDateTime.utc_now(), :day) in 89..90
        body["refresh_token"] || body[:refresh_token]
      end)

      assert [["device", false, nil, nil]] = grant_rows(t, editor)
    end

    test "91 days unused: refresh refused, device gone from the list and purged", %{tenant: t, editor: editor} do
      %{refresh_token: refresh, device_id: device_id} = sign_in_device(t, editor)

      MetriOwl.Repo.query!(
        "UPDATE oauth_grants SET refresh_expires_at = (now() AT TIME ZONE 'utc') - interval '1 day' WHERE kind = 'device'"
      )

      assert {:error, %{code: "invalid_grant"}} =
               OAuth.refresh(
                 %{"grant_type" => "refresh_token", "refresh_token" => refresh, "client_id" => "metriowl-ios"},
                 nil
               )

      assert Devices.list(MetriOwl.Fixtures.actor(t, editor)) == []

      # Maintenance at a fixed point 91 days later removes grant and device.
      assert Devices.purge_expired(t.id, DateTime.add(DateTime.utc_now(), 1, :day)) == 1

      assert MetriOwl.Repo.query!("SELECT count(*) FROM oauth_devices WHERE id = $1::text::uuid", [device_id]).rows == [
               [0]
             ]
    end

    test "reuse of a replaced refresh token after the grace period ends the session", %{tenant: t, editor: editor} do
      %{refresh_token: refresh, access_token: access} = sign_in_device(t, editor)
      params = %{"grant_type" => "refresh_token", "refresh_token" => refresh, "client_id" => "metriowl-ios"}
      {:ok, second} = OAuth.refresh(params, nil)

      MetriOwl.Repo.query!(
        "UPDATE oauth_refresh_tokens SET superseded_at = superseded_at - interval '5 minutes' WHERE superseded_at IS NOT NULL"
      )

      assert {:error, %{code: "invalid_grant"}} = OAuth.refresh(params, nil)
      assert [["device", true, "refresh_reuse", nil]] = grant_rows(t, editor)
      assert api(second["access_token"] || second[:access_token]) |> get("/api/v1/reviews") |> json_response(401)
      assert api(access) |> get("/api/v1/reviews") |> json_response(401)
    end

    test "a new password or role ends every device of the user", %{tenant: t, editor: editor, viewer: viewer} do
      e = sign_in_device(t, editor)
      v = sign_in_device(t, viewer)

      editor
      |> Ash.Changeset.for_update(:update, %{password_hash: MetriOwl.Auth.Passwords.hash("another-password-123")})
      |> Ash.update!(MetriOwl.Tenancy.system_opts(t.id))

      viewer |> Ash.Changeset.for_update(:update, %{role: "editor"}) |> Ash.update!(MetriOwl.Tenancy.system_opts(t.id))

      for token <- [e.access_token, v.access_token],
          do: assert(api(token) |> get("/api/v1/reviews") |> json_response(401))

      assert Devices.list(MetriOwl.Fixtures.actor(t, editor)) == []
    end

    test "signing out in the app ends tokens, list entry and push target", %{tenant: t, editor: editor} do
      %{access_token: token, device_id: device_id} = sign_in_device(t, editor)
      assert api(token) |> delete("/api/v1/devices/self") |> json_response(200)
      assert api(token) |> get("/api/v1/devices/self") |> json_response(401)
      assert Devices.list(MetriOwl.Fixtures.actor(t, editor)) == []
      refute OAuth.device_active?(t.id, device_id)
    end

    test "a new app version shows in the list", %{tenant: t, editor: editor} do
      %{access_token: token} = sign_in_device(t, editor)

      assert %{"data" => %{"appVersion" => "1.1.0"}} =
               api(token)
               |> put_req_header("content-type", "application/json")
               |> patch("/api/v1/devices/self", Jason.encode!(%{appVersion: "1.1.0", osVersion: "iOS 26.2"}))
               |> json_response(200)

      assert [%{app_version: "1.1.0", os_version: "iOS 26.2"}] = Devices.list(MetriOwl.Fixtures.actor(t, editor))
    end
  end

  # ------------------------------------------------------------------------------------------- switch

  describe "workspace switch" do
    test "on by default for existing workspaces", %{tenant: t, other: other} do
      MetriOwl.Repo.query!("DELETE FROM oauth_tenant_settings WHERE tenant_id = ANY($1)", [[t.id, other.id]])
      assert Devices.enabled?(t.id) and Devices.enabled?(other.id)
    end

    test "switching off ends every device and the consent page explains it", %{tenant: t, admin: admin, editor: editor} do
      %{access_token: token} = sign_in_device(t, editor)
      assert :ok = Devices.set_enabled(MetriOwl.Fixtures.actor(t, admin), false)
      assert api(token) |> get("/api/v1/reviews") |> json_response(401)

      {_verifier, challenge} = pkce()
      conn = log_in_user(build_conn(), t, editor)
      id = conn |> authorize(authorize_query(challenge)) |> request_id()
      {:ok, view, html} = live(conn, "/oauth/consent?request=#{id}")
      assert html =~ "Mobile"
      refute has_element?(view, "#oauth-approve")
    end

    test "switching on needs step-up in the web and is refused over the API", %{tenant: t, admin: admin} do
      {web, _session} = AuthFixtures.session_actor(t, admin)
      :ok = Devices.set_enabled(web, false)

      assert {:error, _} = Devices.set_enabled(web, true, %{})
      refute Devices.enabled?(t.id)

      token = full_token(t, admin)

      assert %{"error" => "confirmation_required"} =
               build_conn()
               |> api_headers(t, token)
               |> put_req_header("content-type", "application/json")
               |> put("/api/v1/mobile-apps/settings", Jason.encode!(%{enabled: true}))
               |> json_response(403)

      refute Devices.enabled?(t.id)
      assert :ok = Devices.set_enabled(web, true, %{"stepUpPassword" => TestTenants.password()})
      assert Devices.enabled?(t.id)
    end

    test "the other tenant is not affected", %{tenant: t, other: other, admin: admin, other_admin: other_admin} do
      %{access_token: token} = sign_in_device(other, other_admin)
      :ok = Devices.set_enabled(MetriOwl.Fixtures.actor(t, admin), false)
      assert api(token) |> get("/api/v1/reviews") |> json_response(200)
    end

    test "server-wide off: no new grants, existing ones refused, no device-sign-in in meta", %{
      tenant: t,
      editor: editor
    } do
      %{access_token: token} = sign_in_device(t, editor)
      Application.put_env(:metriowl, :mobile_apps, false)
      on_exit(fn -> Application.put_env(:metriowl, :mobile_apps, true) end)

      assert api(token) |> get("/api/v1/reviews") |> json_response(401)

      {_verifier, challenge} = pkce()
      conn = log_in_user(build_conn(), t, editor) |> authorize(authorize_query(challenge))
      assert redirected_to(conn, 303) == "/oauth/consent"
      refute "device-sign-in" in (get(build_conn(), "/api/v1/meta") |> json_response(200))["data"]["capabilities"]
    end
  end

  # ------------------------------------------------------------------------------------------- lists and API

  describe "signed-in devices" do
    test "removing an own device keeps the others", %{tenant: t, editor: editor} do
      phone = sign_in_device(t, editor, name: "Phone")
      tablet = sign_in_device(t, editor, name: "Tablet")

      assert :ok = Devices.remove(MetriOwl.Fixtures.actor(t, editor), phone.device_id)
      assert api(phone.access_token) |> get("/api/v1/reviews") |> json_response(401)
      assert api(tablet.access_token) |> get("/api/v1/reviews") |> json_response(200)
    end

    test "an admin removes a member's device and the log names the admin", %{tenant: t, admin: admin, editor: editor} do
      %{device_id: device_id, access_token: token} = sign_in_device(t, editor)
      assert :ok = Devices.remove(MetriOwl.Fixtures.actor(t, admin), device_id)
      assert api(token) |> get("/api/v1/reviews") |> json_response(401)

      [entry] =
        MetriOwl.Accounts.AuditLog
        |> Ash.Query.filter(event == "device.removed")
        |> Ash.read!(MetriOwl.Tenancy.system_opts(t.id))

      assert entry.user_id == admin.id
      assert entry.entity_id == device_id
    end

    test "members see their own, other tenants nothing", %{
      tenant: t,
      other: other,
      editor: editor,
      viewer: viewer,
      other_admin: oa
    } do
      %{device_id: device_id} = sign_in_device(t, editor)

      assert Devices.list(MetriOwl.Fixtures.actor(t, viewer)) == []
      assert Devices.list_all(MetriOwl.Fixtures.actor(t, viewer)) == []
      assert Devices.list_all(MetriOwl.Fixtures.actor(other, oa)) == []
      assert {:error, :not_found} = Devices.remove(MetriOwl.Fixtures.actor(t, viewer), device_id)
      assert {:error, :not_found} = Devices.remove(MetriOwl.Fixtures.actor(other, oa), device_id)
      assert OAuth.device_active?(t.id, device_id)
    end

    test "AI connections and devices stay in their own lists", %{tenant: t, admin: admin} do
      :ok = OAuth.set_enabled(MetriOwl.Fixtures.actor(t, admin), true, nil)
      sign_in_device(t, admin)

      assert OAuth.list_grants(MetriOwl.Fixtures.actor(t, admin), :tenant) == []
      assert [_] = Devices.list_all(MetriOwl.Fixtures.actor(t, admin))
    end

    test "self-information for a device, 403 for an API token", %{tenant: t, admin: admin} do
      %{access_token: token} = sign_in_device(t, admin)
      body = api(token) |> get("/api/v1/devices/self") |> json_response(200)
      data = body["data"]

      assert data["name"] == "Toms iPhone"
      assert data["workspace"]["slug"] == to_string(t.slug)
      assert data["user"]["id"] == admin.id
      assert is_binary(data["push"]["senderKey"])
      refute Jason.encode!(body) =~ "mo_app_"

      api_token = full_token(t, admin)

      assert %{"error" => "forbidden"} =
               build_conn() |> api_headers(t, api_token) |> get("/api/v1/devices/self") |> json_response(403)
    end

    test "a device cannot list the workspace's devices", %{tenant: t, admin: admin} do
      %{access_token: token} = sign_in_device(t, admin)
      assert %{"error" => "missing_permission"} = api(token) |> get("/api/v1/devices") |> json_response(403)
    end

    test "a token with security:manage lists and removes devices without secrets", %{
      tenant: t,
      admin: admin,
      editor: editor
    } do
      %{device_id: device_id} = sign_in_device(t, editor)
      token = full_token(t, admin)

      body = build_conn() |> api_headers(t, token) |> get("/api/v1/devices") |> json_response(200)
      assert [%{"id" => ^device_id, "userId" => user_id}] = body["data"]
      assert user_id == editor.id
      refute Jason.encode!(body) =~ "mo_app_"

      assert build_conn() |> api_headers(t, token) |> delete("/api/v1/devices/#{device_id}") |> json_response(200)
      refute OAuth.device_active?(t.id, device_id)
    end
  end

  # ------------------------------------------------------------------------------------------- security page

  describe "security page" do
    test "a member sees and removes only own devices, no workspace section", %{
      tenant: t,
      editor: editor,
      viewer: viewer
    } do
      mine = sign_in_device(t, viewer, name: "Viewer Phone")
      other = sign_in_device(t, editor, name: "Editor Phone")

      {:ok, view, html} = live(log_in_user(build_conn(), t, viewer), "/security")
      assert html =~ "Viewer Phone"
      refute html =~ "Editor Phone"
      refute has_element?(view, "#mobile-toggle-form")
      refute has_element?(view, "#tenant-devices")

      view |> element("#devices-#{mine.device_id} form") |> render_submit()
      refute OAuth.device_active?(t.id, mine.device_id)

      # A forged id of another user's device changes nothing.
      render_submit(view, "device_remove", %{"deviceId" => other.device_id})
      assert OAuth.device_active?(t.id, other.device_id)
    end

    test "an admin sees every device, removes one and switches with step-up", %{tenant: t, admin: admin, editor: editor} do
      %{device_id: device_id} = sign_in_device(t, editor, name: "Editor Phone")
      conn = log_in_user(build_conn(), t, admin)
      {:ok, view, html} = live(conn, "/security")
      assert html =~ "Editor Phone"
      assert has_element?(view, "#tenant-devices-#{device_id}")

      view |> element("#tenant-devices-#{device_id} form") |> render_submit()
      refute OAuth.device_active?(t.id, device_id)

      view |> form("#mobile-toggle-form") |> render_submit()
      refute Devices.enabled?(t.id)

      # Switching on without a step-up keeps it off; with the password it is on.
      view |> form("#mobile-toggle-form") |> render_submit()
      refute Devices.enabled?(t.id)
      view |> form("#mobile-toggle-form", %{stepUpPassword: TestTenants.password()}) |> render_submit()
      assert Devices.enabled?(t.id)
    end

    test "an admin of another tenant sees none of these devices", %{
      tenant: t,
      other: other,
      editor: editor,
      other_admin: oa
    } do
      sign_in_device(t, editor, name: "Editor Phone")
      {:ok, _view, html} = live(log_in_user(build_conn(), other, oa), "/security")
      refute html =~ "Editor Phone"
    end
  end

  # ------------------------------------------------------------------------------------------- audit

  describe "audit" do
    test "sign-in is logged with name and platform, never tokens", %{tenant: t, editor: editor} do
      %{access_token: access, refresh_token: refresh} = sign_in_device(t, editor)

      entries =
        MetriOwl.Accounts.AuditLog
        |> Ash.Query.filter(event in ["device.signed_in", "device.signed_out", "device.removed"])
        |> Ash.read!(MetriOwl.Tenancy.system_opts(t.id))

      assert [%{event: "device.signed_in", detail: detail}] = entries
      assert detail =~ "Toms iPhone" and detail =~ "ios"
      refute detail =~ access or detail =~ refresh or detail =~ "mo_app_"
    end

    test "an answer from the app carries the web's event name and the device as actor", %{tenant: t, editor: editor} do
      app = app_fixture(t)
      review = review_fixture(t, app)
      %{access_token: token, device_id: device_id} = sign_in_device(t, editor)

      assert api(token)
             |> put_req_header("content-type", "application/json")
             |> post("/api/v1/reviews/#{review.id}/notes", Jason.encode!(%{body: "from the app"}))
             |> json_response(201)

      [entry] =
        MetriOwl.Accounts.AuditLog
        |> Ash.Query.filter(entity_id == ^review.id)
        |> Ash.read!(MetriOwl.Tenancy.system_opts(t.id))

      assert entry.actor == "app:#{device_id}"
    end

    test "revoking the token at /api/oauth/revoke is logged as the device signing out", %{tenant: t, editor: editor} do
      %{access_token: access, refresh_token: refresh, device_id: device_id} = sign_in_device(t, editor)

      signed_out = fn ->
        MetriOwl.Accounts.AuditLog
        |> Ash.Query.filter(event == "device.signed_out")
        |> Ash.read!(MetriOwl.Tenancy.system_opts(t.id))
      end

      assert form_post("/api/oauth/revoke", %{token: refresh}).status == 200
      assert api(access) |> get("/api/v1/devices/self") |> json_response(401)

      assert [entry] = signed_out.()
      assert entry.entity_type == "device" and entry.entity_id == device_id
      assert entry.actor == "app:#{device_id}" and entry.user_id == editor.id
      assert entry.detail =~ "client_request"
      refute entry.detail =~ "mo_app_"

      # A second call finds nothing to end and logs nothing more.
      assert form_post("/api/oauth/revoke", %{token: refresh}).status == 200
      assert [_] = signed_out.()
    end
  end

  # ------------------------------------------------------------------------------------------- demo

  describe "demo mode" do
    test "a device signs in to a demo workspace", %{tenant: t, editor: editor} do
      Application.put_env(:metriowl, :demo_mode, true)
      on_exit(fn -> Application.put_env(:metriowl, :demo_mode, false) end)

      %{access_token: token} = sign_in_device(t, editor)
      assert api(token) |> get("/api/v1/reviews") |> json_response(200)
      refute "device-push" in (get(build_conn(), "/api/v1/meta") |> json_response(200))["data"]["capabilities"]
    end
  end
end
