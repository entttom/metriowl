defmodule MetriOwlWeb.Auth.OAuthTest do
  @moduledoc """
  OAuth 2.1 server of the MCP endpoint (`MetriOwl.Auth.OAuth`): discovery, registration, sign-in and consent,
  code with PKCE, rotating refresh tokens with reuse detection, revocation, the access token at `POST /api/mcp`, the
  tenant switch and the connection lists, including attempts across two tenants.
  """
  use MetriOwlWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias MetriOwl.Auth.OAuth
  alias MetriOwl.Auth.OAuth.{Clients, Config, Secrets}

  @claude "https://claude.ai/api/mcp/auth_callback"

  setup do
    tenant = TestTenants.a()
    other = TestTenants.b()
    admin = user_fixture(tenant, role: "admin")
    editor = user_fixture(tenant, role: "editor")
    viewer = user_fixture(tenant, role: "viewer")
    other_admin = user_fixture(other, role: "admin")
    :ok = OAuth.set_enabled(actor(tenant, admin), true, nil)

    %{tenant: tenant, other: other, admin: admin, editor: editor, viewer: viewer, other_admin: other_admin}
  end

  # ------------------------------------------------------------------------------------------- helpers

  defp pkce do
    verifier = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    {verifier, Base.url_encode64(:crypto.hash(:sha256, verifier), padding: false)}
  end

  defp register(redirect_uris \\ [@claude], name \\ "Claude") do
    build_conn()
    |> put_req_header("content-type", "application/json")
    |> post("/api/oauth/register", Jason.encode!(%{redirect_uris: redirect_uris, client_name: name}))
  end

  defp client_id, do: register() |> json_response(201) |> Map.fetch!("client_id")

  defp authorize_query(client_id, challenge, extra \\ %{}) do
    Map.merge(
      %{
        response_type: "code",
        client_id: client_id,
        redirect_uri: @claude,
        code_challenge: challenge,
        code_challenge_method: "S256",
        state: "st-1",
        scope: "mcp offline_access",
        resource: Config.resource()
      },
      extra
    )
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

  defp token(params), do: form_post("/api/oauth/token", params)

  defp callback_params(url) do
    %URI{host: "claude.ai", path: "/api/mcp/auth_callback", query: query} = URI.parse(url)
    URI.decode_query(query)
  end

  # Full flow up to the code: register, authorize, consent (approve) → %{code, verifier, client_id}.
  defp connect_app(tenant, user, form \\ %{}) do
    client_id = client_id()
    {verifier, challenge} = pkce()
    conn = log_in_user(build_conn(), tenant, user)
    id = conn |> authorize(authorize_query(client_id, challenge)) |> request_id()
    {:ok, view, _html} = live(conn, "/oauth/consent?request=#{id}")
    # Submitted as the browser would, so a test can also send values the form does not offer.
    assert {:error, {:redirect, %{to: url}}} = view |> element("#oauth-consent-form") |> render_submit(form)
    params = callback_params(url)
    assert params["state"] == "st-1"
    assert params["iss"] == Config.issuer()
    %{code: params["code"], verifier: verifier, client_id: client_id}
  end

  defp tokens(tenant, user, form \\ %{}) do
    %{code: code, verifier: verifier, client_id: client_id} = connect_app(tenant, user, form)

    body =
      token(%{grant_type: "authorization_code", code: code, code_verifier: verifier, client_id: client_id})
      |> json_response(200)

    Map.put(body, "client_id", client_id)
  end

  defp mcp(access_token, body) do
    build_conn()
    |> put_req_header("authorization", "Bearer " <> access_token)
    |> put_req_header("content-type", "application/json")
    |> post("/api/mcp", Jason.encode!(Map.merge(%{jsonrpc: "2.0", id: 1}, body)))
  end

  defp tool_names(access_token) do
    mcp(access_token, %{method: "tools/list"})
    |> json_response(200)
    |> get_in(["result", "tools"])
    |> Enum.map(& &1["name"])
    # Tools of the operation directory are tested in test/metriowl_web/public/v1_operations_test.exs.
    |> Enum.reject(&MetriOwl.Public.Operations.by_name/1)
    |> Enum.sort()
  end

  defp grant_revoked?(tenant, user) do
    MetriOwl.Repo.query!(
      "SELECT revoked_at IS NOT NULL, revoked_reason FROM oauth_grants WHERE tenant_id = $1 AND user_id = $2",
      [tenant.id, user.id]
    ).rows
  end

  # ------------------------------------------------------------------------------------------- discovery

  describe "discovery" do
    test "protected resource and authorization server metadata" do
      for path <- ["/.well-known/oauth-protected-resource", "/.well-known/oauth-protected-resource/api/mcp"] do
        conn = get(build_conn(), path)
        body = json_response(conn, 200)
        assert body["resource"] == Config.resource()
        assert body["authorization_servers"] == [Config.issuer()]
        assert get_resp_header(conn, "access-control-allow-origin") == ["*"]
      end

      assert get(build_conn(), "/.well-known/oauth-protected-resource/api/other").status == 404

      body = build_conn() |> get("/.well-known/oauth-authorization-server") |> json_response(200)
      assert body["issuer"] == Config.issuer()
      assert body["authorization_endpoint"] == Config.issuer() <> "/oauth/authorize"
      assert body["token_endpoint"] == Config.issuer() <> "/api/oauth/token"
      assert body["code_challenge_methods_supported"] == ["S256"]
      assert body["token_endpoint_auth_methods_supported"] == ["none"]
      assert body["client_id_metadata_document_supported"] == true
    end

    test "a 401 of the MCP endpoint points to the resource metadata" do
      conn =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> post("/api/mcp", Jason.encode!(%{jsonrpc: "2.0", id: 1, method: "initialize"}))

      assert conn.status == 401

      assert get_resp_header(conn, "www-authenticate") ==
               [~s(Bearer resource_metadata="#{Config.issuer()}/.well-known/oauth-protected-resource/api/mcp")]
    end

    test "CORS preflight of the token endpoint" do
      conn = options(build_conn(), "/api/oauth/token")
      assert conn.status == 204
      assert get_resp_header(conn, "access-control-allow-origin") == ["*"]
    end
  end

  # ------------------------------------------------------------------------------------------- registration

  describe "registration" do
    test "accepts known callbacks and loopback, rejects everything else" do
      body = register() |> json_response(201)
      assert "mo_mcp_client_" <> _ = body["client_id"]
      assert body["token_endpoint_auth_method"] == "none"
      assert body["client_name"] == "Claude"

      assert register(["http://localhost:53682/callback"], "Claude Code").status == 201
      assert register(["http://127.0.0.1:9/cb"]).status == 201

      for uris <- [
            ["https://evil.example/cb"],
            ["https://claude.ai/other"],
            ["https://claude.ai/api/mcp/auth_callback?x=1"],
            ["https://claude.ai:8443/api/mcp/auth_callback"],
            ["http://claude.ai/api/mcp/auth_callback"],
            ["https://claude.ai/api/mcp/auth_callback#f"],
            []
          ] do
        assert register(uris) |> json_response(400) |> Map.fetch!("error") == "invalid_redirect_uri",
               "accepted #{inspect(uris)}"
      end

      assert register(["https://chatgpt.com/connector/oauth/abc_1"]).status == 201
      assert register(["https://chatgpt.com/connector/oauth/a/b"]).status == 400
    end

    test "control characters are removed from the client name" do
      body = register([@claude], "Cl\u202Eaude\u0000 App") |> json_response(201)
      assert body["client_name"] == "Cl aude App"
    end

    test "needs a JSON body" do
      conn = form_post("/api/oauth/register", %{redirect_uris: @claude})
      assert json_response(conn, 400)["error"] == "invalid_client_metadata"
    end
  end

  # ------------------------------------------------------------------------------------------- authorize

  describe "authorize" do
    test "unknown client or redirect address never redirects to the app", %{tenant: t, admin: admin} do
      {_verifier, challenge} = pkce()
      conn = authorize(log_in_user(build_conn(), t, admin), authorize_query("nope", challenge))
      assert redirected_to(conn, 303) == "/oauth/consent"

      id = client_id()

      conn =
        authorize(
          log_in_user(build_conn(), t, admin),
          authorize_query(id, challenge, %{redirect_uri: "https://claude.ai/api/mcp/auth_callback2"})
        )

      assert redirected_to(conn, 303) == "/oauth/consent"
    end

    test "errors after a confirmed redirect go back to the app with iss", %{tenant: t, admin: admin} do
      id = client_id()

      conn = authorize(log_in_user(build_conn(), t, admin), authorize_query(id, "short"))
      params = callback_params(redirected_to(conn))
      assert params["error"] == "invalid_request"
      assert params["state"] == "st-1"
      assert params["iss"] == Config.issuer()

      {_v, challenge} = pkce()
      conn = authorize(build_conn(), authorize_query(id, challenge, %{resource: "https://other.example/api/mcp"}))
      assert callback_params(redirected_to(conn))["error"] == "invalid_target"

      conn = authorize(build_conn(), authorize_query(id, challenge, %{scope: "admin"}))
      assert callback_params(redirected_to(conn))["error"] == "invalid_scope"

      conn = authorize(build_conn(), authorize_query(id, challenge, %{response_type: "token"}))
      assert callback_params(redirected_to(conn))["error"] == "unsupported_response_type"
    end

    test "without a session the sign-in comes first and returns to the consent page" do
      {_v, challenge} = pkce()
      conn = authorize(build_conn(), authorize_query(client_id(), challenge))
      assert redirected_to(conn) == "/login"
      assert "/oauth/consent?request=" <> _ = get_session(conn, "return_to")
    end

    test "a resource with default port and trailing slash is the same resource", %{tenant: t, admin: admin} do
      {_v, challenge} = pkce()
      uri = URI.parse(Config.resource())
      variant = "#{uri.scheme}://#{String.upcase(uri.host)}:#{uri.port}#{uri.path}/"

      conn =
        authorize(log_in_user(build_conn(), t, admin), authorize_query(client_id(), challenge, %{resource: variant}))

      assert "/oauth/consent?request=" <> _ = redirected_to(conn)
    end
  end

  # ------------------------------------------------------------------------------------------- consent

  describe "consent" do
    test "shows app, target and the scopes the role may grant", %{tenant: t, viewer: viewer, editor: editor} do
      {_v, challenge} = pkce()
      conn = log_in_user(build_conn(), t, viewer)
      id = conn |> authorize(authorize_query(client_id(), challenge)) |> request_id()
      {:ok, _view, html} = live(conn, "/oauth/consent?request=#{id}")
      assert html =~ "Claude"
      assert html =~ "claude.ai"
      refute html =~ ~s(value="notes:write")
      refute html =~ ~s(value="responses:write")

      conn = log_in_user(build_conn(), t, editor)
      id = conn |> authorize(authorize_query(client_id(), challenge)) |> request_id()
      {:ok, _view, html} = live(conn, "/oauth/consent?request=#{id}")
      assert html =~ ~s(value="notes:write")
      assert html =~ ~s(value="responses:write")
    end

    test "is refused while the tenant has connecting switched off", %{tenant: t, admin: admin} do
      {_v, challenge} = pkce()
      conn = log_in_user(build_conn(), t, admin)
      id = conn |> authorize(authorize_query(client_id(), challenge)) |> request_id()
      :ok = OAuth.set_enabled(actor(t, admin), false, nil)
      {:ok, _view, html} = live(conn, "/oauth/consent?request=#{id}")
      refute html =~ "oauth-consent-form"
      assert html =~ "nicht eingeschaltet" or html =~ "not switched on"
    end

    test "declining sends access_denied back", %{tenant: t, admin: admin} do
      {_v, challenge} = pkce()
      conn = log_in_user(build_conn(), t, admin)
      id = conn |> authorize(authorize_query(client_id(), challenge)) |> request_id()
      {:ok, view, _html} = live(conn, "/oauth/consent?request=#{id}")
      assert {:error, {:redirect, %{to: url}}} = view |> element("#oauth-deny") |> render_click()
      assert callback_params(url)["error"] == "access_denied"

      # The request is used up.
      {:ok, _view, html} = live(conn, "/oauth/consent?request=#{id}")
      refute html =~ "oauth-consent-form"
    end

    test "an older sign-in confirms with the password", %{tenant: t, admin: admin} do
      {_v, challenge} = pkce()
      session = MetriOwl.Auth.Session.new_tenant_session(t.id, admin.id)
      old = Map.put(session, "iat", System.system_time(:millisecond) - 11 * 60_000)

      conn =
        build_conn()
        |> init_test_session(%{})
        |> put_session("mo_session", old)
        |> put_session(:live_socket_id, MetriOwl.Auth.Session.live_socket_id(old))

      id = conn |> authorize(authorize_query(client_id(), challenge)) |> request_id()
      {:ok, view, html} = live(conn, "/oauth/consent?request=#{id}")
      assert html =~ "stepUpPassword"

      html = view |> form("#oauth-consent-form", %{}) |> render_submit()
      assert html =~ "Passwort" or html =~ "password"

      assert {:error, {:redirect, %{to: url}}} =
               view |> form("#oauth-consent-form", %{stepUpPassword: TestTenants.password()}) |> render_submit()

      assert callback_params(url)["code"]
    end
  end

  # ------------------------------------------------------------------------------------------- tokens

  describe "token endpoint" do
    test "code with PKCE gives tokens once; a second use ends the connection", %{tenant: t, admin: admin} do
      %{code: code, verifier: verifier, client_id: client_id} = connect_app(t, admin)
      params = %{grant_type: "authorization_code", code: code, code_verifier: verifier, client_id: client_id}

      body = token(params) |> json_response(200)
      assert "mo_mcp_at_" <> _ = body["access_token"]
      assert "mo_mcp_rt_" <> _ = body["refresh_token"]
      assert body["token_type"] == "Bearer"
      assert body["scope"] == "mcp offline_access"

      assert token(params) |> json_response(400) |> Map.fetch!("error") == "invalid_grant"
      assert [[true, "code_replay"]] = grant_revoked?(t, admin)
      assert mcp(body["access_token"], %{method: "tools/list"}).status == 401
    end

    test "a wrong verifier burns the code", %{tenant: t, admin: admin} do
      %{code: code, client_id: client_id, verifier: verifier} = connect_app(t, admin)
      {wrong, _} = pkce()

      assert token(%{grant_type: "authorization_code", code: code, code_verifier: wrong, client_id: client_id})
             |> json_response(400)
             |> Map.fetch!("error") == "invalid_grant"

      assert token(%{grant_type: "authorization_code", code: code, code_verifier: verifier, client_id: client_id}).status ==
               400

      assert [[true, "code_invalid"]] = grant_revoked?(t, admin)
    end

    test "another client cannot redeem the code", %{tenant: t, admin: admin} do
      %{code: code, verifier: verifier} = connect_app(t, admin)

      assert token(%{grant_type: "authorization_code", code: code, code_verifier: verifier, client_id: client_id()})
             |> json_response(400)
             |> Map.fetch!("error") == "invalid_grant"
    end

    test "refresh rotates; a retry within the grace period gets the same pair; later reuse ends it",
         %{tenant: t, admin: admin} do
      first = tokens(t, admin)
      refresh = %{grant_type: "refresh_token", refresh_token: first["refresh_token"], client_id: first["client_id"]}

      second = token(refresh) |> json_response(200)
      assert second["refresh_token"] != first["refresh_token"]
      assert second["access_token"] != first["access_token"]

      # Retry with the same old token (lost response): the same successor pair again.
      again = token(refresh) |> json_response(200)
      assert again["refresh_token"] == second["refresh_token"]
      assert again["access_token"] == second["access_token"]

      assert tool_names(second["access_token"]) != []

      # After the grace period the old token is a stolen copy: the connection ends.
      MetriOwl.Repo.query!(
        "UPDATE oauth_refresh_tokens SET superseded_at = superseded_at - interval '5 minutes' WHERE superseded_at IS NOT NULL"
      )

      assert token(refresh) |> json_response(400) |> Map.fetch!("error") == "invalid_grant"
      assert [[true, "refresh_reuse"]] = grant_revoked?(t, admin)
      assert mcp(second["access_token"], %{method: "tools/list"}).status == 401
    end

    test "refresh with another client id is refused", %{tenant: t, admin: admin} do
      first = tokens(t, admin)

      assert token(%{grant_type: "refresh_token", refresh_token: first["refresh_token"], client_id: client_id()})
             |> json_response(400)
             |> Map.fetch!("error") == "invalid_grant"
    end

    test "form body, grant type and repeated parameters", %{tenant: t, admin: admin} do
      conn =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> post("/api/oauth/token", Jason.encode!(%{grant_type: "refresh_token"}))

      assert json_response(conn, 400)["error"] == "invalid_request"
      assert token(%{grant_type: "password"}) |> json_response(400) |> Map.fetch!("error") == "unsupported_grant_type"

      %{code: code, verifier: verifier} = connect_app(t, admin)

      conn =
        build_conn()
        |> put_req_header("content-type", "application/x-www-form-urlencoded")
        |> post(
          "/api/oauth/token",
          "grant_type=authorization_code&code[]=#{code}&code_verifier=#{verifier}"
        )

      assert json_response(conn, 400)["error"] == "invalid_request"
    end

    test "revocation by the client ends the connection", %{tenant: t, admin: admin} do
      body = tokens(t, admin)
      assert form_post("/api/oauth/revoke", %{token: body["refresh_token"]}).status == 200
      assert mcp(body["access_token"], %{method: "tools/list"}).status == 401
      # Unknown tokens are no error (RFC 7009).
      assert form_post("/api/oauth/revoke", %{token: "mo_mcp_rt_unknown"}).status == 200
    end
  end

  # ------------------------------------------------------------------------------------------- MCP

  describe "MCP endpoint with an access token" do
    test "tools follow the granted scopes; no tenant header needed", %{tenant: t, admin: admin} do
      only_analytics = tokens(t, admin, %{"scopes" => []})

      assert tool_names(only_analytics["access_token"]) == [
               "apps_health",
               "apps_list",
               "executive_briefs",
               "knowledge_graph"
             ]

      full = tokens(t, admin, %{"scopes" => ["reviews:read", "incidents:read", "notes:write"]})
      names = tool_names(full["access_token"])
      assert "reviews_search" in names
      assert "incidents_list" in names
      assert "review_add_note" in names

      result = mcp(full["access_token"], %{method: "initialize"}) |> json_response(200)
      assert result["result"]["serverInfo"]["name"] == "MetriOwl"
    end

    test "a viewer cannot grant notes:write even when the form sends it", %{tenant: t, viewer: viewer} do
      body = tokens(t, viewer, %{"scopes" => ["notes:write", "reviews:read"]})
      names = tool_names(body["access_token"])
      assert "reviews_search" in names
      refute "review_add_note" in names
    end

    test "the access token is not accepted by the REST API", %{tenant: t, admin: admin} do
      body = tokens(t, admin)

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer " <> body["access_token"])
        |> put_req_header("x-metriowl-tenant", to_string(t.slug))
        |> get("/api/v1/analytics")

      assert conn.status == 401
    end

    test "a new password ends the connection", %{tenant: t, admin: admin} do
      body = tokens(t, admin)
      assert tool_names(body["access_token"]) != []

      admin
      |> Ash.Changeset.for_update(:update, %{password_hash: MetriOwl.Auth.Passwords.hash("another-password-123")})
      |> Ash.update!(MetriOwl.Tenancy.system_opts(t.id))

      assert mcp(body["access_token"], %{method: "tools/list"}).status == 401
      assert [[true, "credentials_changed"]] = grant_revoked?(t, admin)
    end

    test "a disabled user is refused but stays connected", %{tenant: t, editor: editor} do
      body = tokens(t, editor)

      editor
      |> Ash.Changeset.for_update(:update, %{enabled: false})
      |> Ash.update!(MetriOwl.Tenancy.system_opts(t.id))

      assert mcp(body["access_token"], %{method: "tools/list"}).status == 401
      assert [[false, nil]] = grant_revoked?(t, editor)
    end

    test "switching off ends every connection of the tenant", %{tenant: t, admin: admin, editor: editor} do
      a = tokens(t, admin)
      e = tokens(t, editor)
      :ok = OAuth.set_enabled(actor(t, admin), false, nil)

      for body <- [a, e], do: assert(mcp(body["access_token"], %{method: "tools/list"}).status == 401)
      assert [[true, "disabled_for_tenant"]] = grant_revoked?(t, editor)
      refute OAuth.enabled?(t.id)
    end

    test "an expired access token is refused", %{tenant: t, admin: admin} do
      body = tokens(t, admin)
      MetriOwl.Repo.query!("UPDATE oauth_access_tokens SET expires_at = expires_at - interval '2 hours'")
      assert mcp(body["access_token"], %{method: "tools/list"}).status == 401
    end
  end

  # ------------------------------------------------------------------------------------------- management

  describe "connection lists and tenants" do
    test "users see their own, admins the tenant's, never across tenants",
         %{tenant: t, other: other, admin: admin, editor: editor, other_admin: other_admin} do
      tokens(t, editor)
      tokens(t, admin)

      assert [own] = OAuth.list_grants(actor(t, editor), :own)
      assert own.user_id == editor.id
      assert OAuth.list_grants(actor(t, editor), :tenant) |> Enum.map(& &1.user_id) == [editor.id]
      assert length(OAuth.list_grants(actor(t, admin), :tenant)) == 2

      assert OAuth.list_grants(actor(other, other_admin), :tenant) == []
      assert {:error, _} = OAuth.disconnect(actor(other, other_admin), own.id)
      assert {:error, _} = OAuth.disconnect(actor(t, user_fixture(t, role: "editor")), own.id)

      # A forged actor with the other tenant's id but this tenant's grant still finds nothing.
      forged = %{actor(other, other_admin) | user_id: editor.id}
      assert OAuth.list_grants(forged, :own) == []

      assert :ok = OAuth.disconnect(actor(t, admin), own.id)
      assert OAuth.list_grants(actor(t, editor), :own) == []
    end

    test "only admins switch it, and the other tenant stays off", %{tenant: t, other: other, editor: editor} do
      assert {:error, _} = OAuth.set_enabled(actor(t, editor), false, nil)
      assert OAuth.enabled?(t.id)
      refute OAuth.enabled?(other.id)
    end

    test "a user of a tenant with connecting off cannot connect", %{other: other, other_admin: other_admin} do
      {_v, challenge} = pkce()
      conn = log_in_user(build_conn(), other, other_admin)
      id = conn |> authorize(authorize_query(client_id(), challenge)) |> request_id()
      {:ok, _view, html} = live(conn, "/oauth/consent?request=#{id}")
      refute html =~ "oauth-consent-form"
    end

    test "connected apps on the security page and in the API settings", %{tenant: t, admin: admin, editor: editor} do
      tokens(t, editor)

      {:ok, view, html} = live(log_in_user(build_conn(), t, editor), "/security")
      assert html =~ "Claude"
      [grant] = OAuth.list_grants(actor(t, editor), :own)
      view |> element("#connected-apps-#{grant.id} form") |> render_submit()
      assert OAuth.list_grants(actor(t, editor), :own) == []

      tokens(t, editor)
      {:ok, _view, html} = live(log_in_user(build_conn(), t, admin), "/settings/api/ai")
      assert html =~ Config.resource()
      assert html =~ editor.display_name
    end

    test "switching on in the settings needs a step-up", %{tenant: t, admin: admin} do
      :ok = OAuth.set_enabled(actor(t, admin), false, nil)
      {:ok, view, _html} = live(log_in_user(build_conn(), t, admin), "/settings/api/ai")

      view |> form("#oauth-toggle-form") |> render_submit()
      refute OAuth.enabled?(t.id)

      view |> form("#oauth-toggle-form", %{stepUpPassword: TestTenants.password()}) |> render_submit()
      assert OAuth.enabled?(t.id)

      view |> form("#oauth-toggle-form") |> render_submit()
      refute OAuth.enabled?(t.id)
    end
  end

  # ------------------------------------------------------------------------------------------- client metadata documents

  describe "permission matrix" do
    test "limits what the consent page offers and what a connection may do", %{tenant: t, admin: admin, viewer: viewer} do
      create!(t, MetriOwl.Auth.ApiPermission, %{permission: "aso:read", role: "viewer", allowed: false})
      {_v, challenge} = pkce()
      conn = log_in_user(build_conn(), t, viewer)
      id = conn |> authorize(authorize_query(client_id(), challenge)) |> request_id()
      {:ok, _view, html} = live(conn, "/oauth/consent?request=#{id}")
      refute html =~ ~s(value="aso:read")
      assert html =~ ~s(value="sales:read")
      refute html =~ ~s(value="users:manage")

      body = tokens(t, admin, %{"scopes" => ["reviews:read"]})
      assert "reviews_search" in tool_names(body["access_token"])

      create!(t, MetriOwl.Auth.ApiPermission, %{permission: "reviews:read", role: "admin", allowed: false})
      refute "reviews_search" in tool_names(body["access_token"])
    end

    test "manage always needs the confirmation and ends within 90 days", %{tenant: t, admin: admin} do
      create!(t, MetriOwl.Auth.ApiPermission, %{permission: "users:manage", role: "admin", allowed: true})
      {_v, challenge} = pkce()
      conn = log_in_user(build_conn(), t, admin)
      id = conn |> authorize(authorize_query(client_id(), challenge)) |> request_id()
      {:ok, view, html} = live(conn, "/oauth/consent?request=#{id}")
      assert html =~ ~s(value="users:manage")

      html = view |> element("#oauth-consent-form") |> render_submit(%{"scopes" => ["users:manage"]})
      assert html =~ "Passwort" or html =~ "password"

      assert {:error, {:redirect, %{to: url}}} =
               view
               |> element("#oauth-consent-form")
               |> render_submit(%{"scopes" => ["users:manage"], "stepUpPassword" => TestTenants.password()})

      assert callback_params(url)["code"]

      %{rows: [[days]]} =
        MetriOwl.Repo.query!(
          "SELECT EXTRACT(EPOCH FROM (absolute_expires_at - now())) / 86400 FROM oauth_grants WHERE user_id = $1 ORDER BY created_at DESC LIMIT 1",
          [admin.id]
        )

      assert days |> Decimal.new() |> Decimal.to_float() <= 90.01
    end
  end

  describe "client metadata documents" do
    @cimd "https://claude.ai/oauth/claude-code-client-metadata"

    test "a document on an allowed host is fetched and used", %{tenant: t, admin: admin} do
      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        assert conn.host == "claude.ai"

        Req.Test.json(conn, %{
          client_id: @cimd,
          client_name: "Claude Code",
          redirect_uris: ["http://localhost/callback", "https://evil.example/cb"]
        })
      end)

      {_v, challenge} = pkce()

      conn =
        authorize(
          log_in_user(build_conn(), t, admin),
          authorize_query(@cimd, challenge, %{redirect_uri: "http://localhost:61234/callback"})
        )

      assert "/oauth/consent?request=" <> _ = redirected_to(conn)

      conn =
        authorize(
          log_in_user(build_conn(), t, admin),
          authorize_query(@cimd, challenge, %{redirect_uri: "https://evil.example/cb"})
        )

      assert redirected_to(conn, 303) == "/oauth/consent"
    end

    test "a document naming another client id is rejected; other hosts are never fetched", %{tenant: t, admin: admin} do
      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        Req.Test.json(conn, %{client_id: "https://claude.ai/other", redirect_uris: [@claude]})
      end)

      {_v, challenge} = pkce()
      conn = authorize(log_in_user(build_conn(), t, admin), authorize_query(@cimd, challenge))
      assert redirected_to(conn, 303) == "/oauth/consent"

      refute Clients.metadata_url?("https://evil.example/client.json")
      refute Clients.metadata_url?("https://claude.ai/")
      refute Clients.metadata_url?("https://claude.ai/x?y=1")
    end
  end

  describe "secrets" do
    test "successor pairs only open with the superseded token" do
      sealed = Secrets.seal_successor("old", {"a", "b"})
      assert Secrets.open_successor("old", sealed) == {"a", "b"}
      assert Secrets.open_successor("other", sealed) == nil
      assert Secrets.open_successor("old", "garbage") == nil
    end
  end
end
