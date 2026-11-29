defmodule MetriOwlWeb.Auth.APIOperationsTest do
  @moduledoc """
  Operations of the Auth area over REST and MCP (`MetriOwl.Auth.APIOperations`): users, API tokens, AI connections,
  SSO and the activity log, with the API-only rules (no escalation of the own user, no `manage` for new tokens,
  switching AI connections on only in the web) and attempts across tenants A and B.
  """
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.PublicFixtures

  require Ash.Query

  alias MetriOwl.Accounts.{AuditLog, User}
  alias MetriOwl.Auth.{OAuth, OIDC, Users}
  alias MetriOwl.Auth.OAuth.Config
  alias MetriOwl.Tenancy

  @claude "https://claude.ai/api/mcp/auth_callback"

  setup do
    a = TestTenants.a()
    b = TestTenants.b()
    admin = TestTenants.admin(a)
    %{a: a, b: b, admin: admin, token: full_token(a, admin), b_token: full_token(b, TestTenants.admin(b))}
  end

  defp call(tenant, token, method, path, body \\ nil, headers \\ []) do
    conn =
      build_conn()
      |> api_headers(tenant, token)
      |> put_req_header("accept", "application/json")

    conn = Enum.reduce(headers, conn, fn {k, v}, c -> put_req_header(c, k, v) end)

    case body do
      nil ->
        dispatch(conn, MetriOwlWeb.Endpoint, method, "/api" <> path)

      body ->
        conn
        |> put_req_header("content-type", "application/json")
        |> dispatch(MetriOwlWeb.Endpoint, method, "/api" <> path, Jason.encode!(body))
    end
  end

  defp mcp(tenant, token, name, arguments) do
    build_conn()
    |> api_headers(tenant, token)
    |> put_req_header("content-type", "application/json")
    |> post(
      "/api/mcp",
      Jason.encode!(%{jsonrpc: "2.0", id: 1, method: "tools/call", params: %{name: name, arguments: arguments}})
    )
    |> json_response(200)
  end

  defp audit(tenant, event) do
    AuditLog
    |> Ash.Query.filter(event == ^event)
    |> Ash.Query.sort(created_at: :asc)
    |> Ash.read!(Tenancy.system_opts(tenant.id))
  end

  defp token_id(tenant, raw) do
    hash = MetriOwl.Crypto.sha256_hex(raw)

    MetriOwl.Accounts.ApiToken
    |> Ash.Query.filter(token_hash == ^hash)
    |> Ash.read_one!(Tenancy.system_opts(tenant.id))
    |> Map.fetch!(:id)
  end

  defp reload(tenant, user), do: Ash.get!(User, user.id, Tenancy.system_opts(tenant.id))

  # ------------------------------------------------------------------------------------------------ users

  describe "users" do
    test "list and read, without secrets; other tenants and viewers get nothing", %{a: a, b: b, token: token} = ctx do
      editor = user_fixture(a, role: "editor", access_all_apps: false)
      app = app_fixture(a)
      create!(a, MetriOwl.Accounts.UserAppAccess, %{user_id: editor.id, app_id: app.id})

      %{"data" => users} = call(a, token, :get, "/v1/users") |> json_response(200)
      row = Enum.find(users, &(&1["id"] == editor.id))
      assert row["role"] == "editor" and row["appIds"] == [app.id] and row["accessAllApps"] == false
      refute Jason.encode!(users) =~ "password"

      assert %{"data" => %{"email" => email}} = call(a, token, :get, "/v1/users/#{editor.id}") |> json_response(200)
      assert email == editor.email

      assert call(b, ctx.b_token, :get, "/v1/users/#{editor.id}") |> json_response(404)
      %{"data" => b_users} = call(b, ctx.b_token, :get, "/v1/users") |> json_response(200)
      refute Enum.any?(b_users, &(&1["id"] == editor.id))

      open_matrix!(a)
      viewer = user_fixture(a, role: "viewer")
      viewer_token = api_token(a, viewer, ["users:manage", "reviews:read"])
      assert %{"error" => "missing_permission"} = call(a, viewer_token, :get, "/v1/users") |> json_response(403)
    end

    test "create an editor with two apps: audited with the token as actor, no password returned", %{
      a: a,
      token: token
    } do
      apps = [app_fixture(a), app_fixture(a)]
      app_ids = Enum.map(apps, & &1.id)

      body =
        call(a, token, :post, "/v1/users", %{
          displayName: "Api Editor",
          email: "Api.Editor@example.test",
          password: "a-long-password-123",
          role: "editor",
          appIds: app_ids
        })
        |> json_response(201)

      assert %{"data" => %{"id" => id, "role" => "editor", "email" => "api.editor@example.test"}} = body
      assert Enum.sort(body["data"]["appIds"]) == Enum.sort(app_ids)
      refute Jason.encode!(body) =~ "a-long-password-123"
      refute Map.has_key?(body["data"], "password")

      assert [entry] = audit(a, "user.created")
      assert entry.entity_id == id and entry.actor == "api:#{token_id(a, token)}"

      assert %{"error" => "validation_failed", "fields" => %{"password" => _}} =
               call(a, token, :post, "/v1/users", %{displayName: "X", email: "x@example.test", password: "short"})
               |> json_response(422)
    end

    test "admins are made only in the web: no admin creation, promotion or admin password over the API", %{
      a: a,
      token: token
    } do
      assert %{"error" => "confirmation_required"} =
               call(a, token, :post, "/v1/users", %{
                 displayName: "Second Admin",
                 email: "second.admin@example.test",
                 password: "a-long-password-123",
                 role: "admin"
               })
               |> json_response(403)

      refute Enum.any?(
               MetriOwl.Auth.Users.list(actor(a, TestTenants.admin(a))),
               &(&1.email == "second.admin@example.test")
             )

      editor = user_fixture(a, role: "editor")

      assert %{"error" => "confirmation_required"} =
               call(a, token, :patch, "/v1/users/#{editor.id}", %{role: "admin"}) |> json_response(403)

      assert reload(a, editor).role == "editor"

      other_admin = user_fixture(a, role: "admin")
      old_hash = reload(a, other_admin).password_hash

      assert %{"error" => "confirmation_required"} =
               call(a, token, :patch, "/v1/users/#{other_admin.id}", %{newPassword: "another-long-pass-1"})
               |> json_response(403)

      assert reload(a, other_admin).password_hash == old_hash

      # Other changes of an admin still work (and pass the step-up with the confirmed credential).
      assert %{"data" => %{"displayName" => "Renamed Admin"}} =
               call(a, token, :patch, "/v1/users/#{other_admin.id}", %{displayName: "Renamed Admin"})
               |> json_response(200)
    end

    test "change role, app access, deactivate and reset the password of another user", %{a: a, token: token} do
      user = user_fixture(a, role: "viewer", access_all_apps: true)
      app = app_fixture(a)

      assert %{"data" => %{"role" => "editor", "accessAllApps" => false, "appIds" => [app_id]}} =
               call(a, token, :patch, "/v1/users/#{user.id}", %{
                 role: "editor",
                 accessAllApps: false,
                 appIds: [app.id]
               })
               |> json_response(200)

      assert app_id == app.id
      assert reload(a, user).role == "editor"
      # Fields left out keep their value.
      assert reload(a, user).display_name == user.display_name

      old_hash = reload(a, user).password_hash

      assert %{"data" => %{"enabled" => false}} =
               call(a, token, :patch, "/v1/users/#{user.id}", %{enabled: false, newPassword: "another-long-pass-1"})
               |> json_response(200)

      refute reload(a, user).enabled
      assert reload(a, user).password_hash != old_hash
      assert [_, _] = audit(a, "user.updated")
    end

    test "the last active admin cannot be disabled", %{a: a, admin: admin, token: token} do
      assert Users.active_admins(a.id) == 1

      assert %{"error" => "unprocessable", "detail" => detail} =
               call(a, token, :patch, "/v1/users/#{admin.id}", %{enabled: false}) |> json_response(422)

      assert detail =~ "last active admin"
      assert reload(a, admin).enabled
    end

    test "a credential cannot change the role or app access of its own user", %{a: a, admin: admin, token: token} do
      app = app_fixture(a)

      assert %{"error" => "permission_escalation"} =
               call(a, token, :patch, "/v1/users/#{admin.id}", %{role: "editor"}) |> json_response(403)

      assert %{"error" => "permission_escalation"} =
               call(a, token, :patch, "/v1/users/#{admin.id}", %{accessAllApps: false, appIds: [app.id]})
               |> json_response(403)

      assert reload(a, admin).role == "admin"

      # Other fields of the own user are fine.
      assert %{"data" => %{"displayName" => "Renamed Admin"}} =
               call(a, token, :patch, "/v1/users/#{admin.id}", %{displayName: "Renamed Admin"}) |> json_response(200)
    end

    test "Telegram link and unlink; another tenant's user is not found", %{a: a, b: b, token: token} = ctx do
      user = user_fixture(a)

      assert %{"data" => %{"telegramUserId" => "123456"}} =
               call(a, token, :put, "/v1/users/#{user.id}/telegram", %{telegramUserId: "123456"}) |> json_response(200)

      assert [_] = audit(a, "user.telegram_link_updated")

      assert %{"error" => "unprocessable"} =
               call(a, token, :put, "/v1/users/#{user.id}/telegram", %{telegramUserId: "abc"}) |> json_response(422)

      assert %{"data" => %{"telegramUserId" => nil}} =
               call(a, token, :put, "/v1/users/#{user.id}/telegram", %{telegramUserId: nil}) |> json_response(200)

      assert call(b, ctx.b_token, :put, "/v1/users/#{user.id}/telegram", %{telegramUserId: "1"}) |> json_response(404)
      assert call(b, ctx.b_token, :patch, "/v1/users/#{user.id}", %{role: "viewer"}) |> json_response(404)
    end

    test "over MCP", %{a: a, token: token} do
      user = user_fixture(a, role: "viewer")
      result = mcp(a, token, "users_user_update", %{id: user.id, role: "editor"})
      assert result["result"]["structuredContent"]["data"]["role"] == "editor"

      denied = mcp(a, api_token(a, TestTenants.admin(a), ["analytics:read"]), "users_user_list", %{})
      assert denied["error"]["code"] == -32_001
    end
  end

  # ------------------------------------------------------------------------------------------------ tokens

  describe "tokens" do
    setup %{a: a, admin: admin} do
      open_matrix!(a)

      caller =
        api_token(a, admin, ["security:manage", "reviews:read", "reviews:write"], %{
          expires_at: DateTime.add(DateTime.utc_now(), 7 * 86_400, :second)
        })

      %{caller: caller}
    end

    test "create a token: value returned once, audited, usable; list never shows it", %{a: a, caller: caller} do
      body = call(a, caller, :post, "/v1/tokens", %{name: "Script", scopes: ["reviews:read"]}) |> json_response(201)
      assert %{"data" => %{"token" => "mo_" <> _ = raw, "id" => id, "scopes" => ["reviews:read"]}} = body
      assert {:ok, expires, _} = DateTime.from_iso8601(body["data"]["expiresAt"])
      assert DateTime.diff(expires, DateTime.utc_now(), :day) in 89..90

      assert [%{entity_id: ^id}] = audit(a, "api_token.created")

      assert %{"data" => %{"effective" => ["reviews:read"]}} =
               call(a, raw, :get, "/v1/permissions/me") |> json_response(200)

      %{"data" => tokens} = call(a, caller, :get, "/v1/tokens") |> json_response(200)
      row = Enum.find(tokens, &(&1["id"] == id))
      assert row["createdVia"] == "api" and row["live"] == true and row["prefix"] == String.slice(raw, 0, 12)
      refute Jason.encode!(tokens) =~ raw
      refute Jason.encode!(tokens) =~ "tokenHash"
    end

    test "more permissions than the caller: 403 permission_escalation", %{a: a, caller: caller} do
      assert %{"error" => "permission_escalation"} =
               call(a, caller, :post, "/v1/tokens", %{name: "More", scopes: ["sales:read"]}) |> json_response(403)

      assert audit(a, "api_token.created") == []
    end

    test "a manage permission: 403 confirmation_required, also for a non-admin user", %{a: a, caller: caller} do
      assert %{"error" => "confirmation_required"} =
               call(a, caller, :post, "/v1/tokens", %{name: "Manage", scopes: ["security:manage"]})
               |> json_response(403)

      editor = user_fixture(a, role: "editor")

      assert %{"error" => "confirmation_required"} =
               call(a, caller, :post, "/v1/tokens", %{name: "M", scopes: ["apps:manage"], userId: editor.id})
               |> json_response(403)
    end

    test "expiry beyond 90 days is rejected", %{a: a, caller: caller} do
      late = Date.utc_today() |> Date.add(120) |> Date.to_iso8601()

      assert %{"error" => "unprocessable"} =
               call(a, caller, :post, "/v1/tokens", %{name: "Late", scopes: ["reviews:read"], expiresAt: late})
               |> json_response(422)
    end

    test "revoke a token of the workspace; tenant B cannot", %{a: a, b: b, admin: admin, caller: caller} = ctx do
      victim = api_token(a, admin, ["reviews:read"])
      id = token_id(a, victim)

      assert call(b, ctx.b_token, :delete, "/v1/tokens/#{id}") |> json_response(404)
      assert call(a, victim, :get, "/v1/permissions/me") |> json_response(200)

      assert %{"data" => %{"revoked" => true}} = call(a, caller, :delete, "/v1/tokens/#{id}") |> json_response(200)
      assert call(a, victim, :get, "/v1/permissions/me") |> json_response(401)
      assert [%{entity_id: ^id}] = audit(a, "api_token.revoked")
    end

    test "DELETE /v1/tokens/self revokes exactly the calling token, without security:manage", %{a: a} do
      editor = user_fixture(a, role: "editor")
      own = api_token(a, editor, ["reviews:read"])
      other = api_token(a, editor, ["reviews:read"])

      assert %{"data" => %{"revoked" => true}} = call(a, own, :delete, "/v1/tokens/self") |> json_response(200)
      assert call(a, own, :get, "/v1/permissions/me") |> json_response(401)
      assert call(a, other, :get, "/v1/permissions/me") |> json_response(200)
    end
  end

  # ------------------------------------------------------------------------------------------------ AI connections

  defp register_client do
    build_conn()
    |> put_req_header("content-type", "application/json")
    |> post("/api/oauth/register", Jason.encode!(%{redirect_uris: [@claude], client_name: "Claude"}))
    |> json_response(201)
    |> Map.fetch!("client_id")
  end

  # Full OAuth flow (register, authorize, consent, code exchange) → access token of a connected app.
  defp connect_app(tenant, user) do
    client_id = register_client()
    verifier = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    challenge = Base.url_encode64(:crypto.hash(:sha256, verifier), padding: false)
    conn = log_in_user(build_conn(), tenant, user)

    query = %{
      response_type: "code",
      client_id: client_id,
      redirect_uri: @claude,
      code_challenge: challenge,
      code_challenge_method: "S256",
      state: "st-1",
      scope: "mcp offline_access",
      resource: Config.resource()
    }

    "/oauth/consent?request=" <> id = conn |> get("/oauth/authorize?" <> URI.encode_query(query)) |> redirected_to()
    {:ok, view, _html} = live(conn, "/oauth/consent?request=#{id}")
    assert {:error, {:redirect, %{to: url}}} = view |> element("#oauth-consent-form") |> render_submit(%{})
    %{"code" => code} = url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()

    build_conn()
    |> put_req_header("content-type", "application/x-www-form-urlencoded")
    |> post(
      "/api/oauth/token",
      URI.encode_query(%{grant_type: "authorization_code", code: code, code_verifier: verifier, client_id: client_id})
    )
    |> json_response(200)
    |> Map.fetch!("access_token")
  end

  defp oauth_mcp(access_token, name, arguments) do
    build_conn()
    |> put_req_header("authorization", "Bearer " <> access_token)
    |> put_req_header("content-type", "application/json")
    |> post(
      "/api/mcp",
      Jason.encode!(%{jsonrpc: "2.0", id: 1, method: "tools/call", params: %{name: name, arguments: arguments}})
    )
    |> json_response(200)
  end

  describe "AI connections" do
    setup %{a: a, admin: admin} do
      :ok = OAuth.set_enabled(actor(a, admin), true, nil)
      :ok
    end

    test "list and disconnect one; tenant B sees and ends none", %{a: a, b: b, token: token} = ctx do
      user = user_fixture(a, role: "editor")
      access = connect_app(a, user)

      %{"data" => [grant]} = call(a, token, :get, "/v1/ai-connections") |> json_response(200)
      assert grant["userId"] == user.id and grant["clientName"] == "Claude"
      refute Jason.encode!(grant) =~ access

      assert %{"data" => []} = call(b, ctx.b_token, :get, "/v1/ai-connections") |> json_response(200)
      assert call(b, ctx.b_token, :delete, "/v1/ai-connections/#{grant["id"]}") |> json_response(404)

      assert %{"data" => %{"disconnected" => true}} =
               call(a, token, :delete, "/v1/ai-connections/#{grant["id"]}") |> json_response(200)

      assert %{"data" => []} = call(a, token, :get, "/v1/ai-connections") |> json_response(200)
      assert [_] = audit(a, "oauth_app.disconnected")
    end

    test "switch off ends every connection; switching on is refused", %{a: a, token: token} do
      access = connect_app(a, user_fixture(a, role: "viewer"))

      assert %{"data" => %{"enabled" => true}} =
               call(a, token, :get, "/v1/ai-connections/settings") |> json_response(200)

      assert %{"data" => %{"enabled" => false}} =
               call(a, token, :put, "/v1/ai-connections/settings", %{enabled: false}) |> json_response(200)

      refute OAuth.enabled?(a.id)
      assert OAuth.list_grants(actor(a, TestTenants.admin(a)), :tenant) == []
      # The app's access token no longer works.
      assert build_conn()
             |> put_req_header("authorization", "Bearer " <> access)
             |> put_req_header("content-type", "application/json")
             |> post("/api/mcp", Jason.encode!(%{jsonrpc: "2.0", id: 1, method: "tools/list"}))
             |> Map.fetch!(:status) == 401

      assert [%{detail: detail}] = audit(a, "oauth_settings.updated") |> Enum.filter(&(&1.actor =~ "api:"))
      assert detail =~ "\"enabled\":false"

      assert %{"error" => "confirmation_required"} =
               call(a, token, :put, "/v1/ai-connections/settings", %{enabled: true}) |> json_response(403)

      refute OAuth.enabled?(a.id)
    end

    test "a connected app revokes its own connection through MCP", %{a: a, token: token} do
      access = connect_app(a, user_fixture(a, role: "viewer"))
      result = oauth_mcp(access, "security_token_self_revoke", %{})
      assert result["result"]["structuredContent"]["data"]["revoked"] == true
      assert %{"data" => []} = call(a, token, :get, "/v1/ai-connections") |> json_response(200)
      assert [entry] = audit(a, "oauth_app.disconnected")
      assert entry.actor =~ "oauth:"
    end
  end

  # ------------------------------------------------------------------------------------------------ SSO

  describe "SSO" do
    test "an SSO set-up that provisions admins stays web-only", %{a: a, token: token} do
      MetriOwl.TestDNS.put("sso.example.com", [{93, 184, 216, 34}])

      assert %{"error" => "confirmation_required"} =
               call(a, token, :patch, "/v1/sso", %{
                 enabled: true,
                 issuer: "https://sso.example.com/",
                 clientId: "metriowl",
                 clientSecret: "super-secret-value",
                 allowedDomains: "example.com",
                 autoProvision: true,
                 defaultRole: "admin"
               })
               |> json_response(403)

      refute MetriOwl.Auth.OIDC.settings(a.id).enabled
    end

    test "read without the secret, change with the secret write-only", %{a: a, b: b, token: token} = ctx do
      MetriOwl.TestDNS.put("sso.example.com", [{93, 184, 216, 34}])

      assert %{"data" => %{"enabled" => false, "clientSecretConfigured" => false}} =
               call(a, token, :get, "/v1/sso") |> json_response(200)

      body =
        call(a, token, :patch, "/v1/sso", %{
          enabled: true,
          issuer: "https://sso.example.com/",
          clientId: "metriowl",
          clientSecret: "super-secret-value",
          allowedDomains: "example.com",
          defaultRole: "editor"
        })
        |> json_response(200)

      assert %{"data" => %{"active" => true, "issuer" => "https://sso.example.com", "clientSecretConfigured" => true}} =
               body

      refute Jason.encode!(body) =~ "super-secret-value"
      assert OIDC.settings(a.id).default_role == "editor"
      assert [_] = audit(a, "oidc.settings_updated")

      # Fields left out keep their value, including the secret.
      assert %{"data" => %{"clientSecretConfigured" => true, "autoProvision" => true}} =
               call(a, token, :patch, "/v1/sso", %{autoProvision: true}) |> json_response(200)

      assert %{"data" => %{"clientSecretConfigured" => false}} =
               call(a, token, :patch, "/v1/sso", %{clearClientSecret: true}) |> json_response(200)

      assert %{"error" => "unprocessable"} =
               call(a, token, :patch, "/v1/sso", %{allowedDomains: nil, enabled: true}) |> json_response(422)

      assert %{"data" => %{"enabled" => false}} = call(b, ctx.b_token, :get, "/v1/sso") |> json_response(200)
    end
  end

  # ------------------------------------------------------------------------------------------------ activity log

  describe "activity log" do
    test "paged with filters and labels; another tenant sees only its own",
         %{a: a, b: b, admin: admin, token: token} = ctx do
      for i <- 1..3,
          do: MetriOwl.Audit.log(a.id, "user.updated", entity_type: "user", entity_id: "u#{i}", actor: actor(a, admin))

      MetriOwl.Audit.log(a.id, "review.status_changed", entity_type: "review", entity_id: "r1", actor: "system")

      first = call(a, token, :get, "/v1/activity?category=account&limit=2&locale=de") |> json_response(200)
      assert [%{"event" => "user.updated", "category" => "account", "eventLabel" => label} = entry, _] = first["data"]
      assert is_binary(label) and entry["actorName"] == admin.display_name

      second =
        call(a, token, :get, "/v1/activity?category=account&limit=2&cursor=#{first["nextCursor"]}")
        |> json_response(200)

      ids = Enum.map(first["data"] ++ second["data"], & &1["id"])
      assert length(ids) == length(Enum.uniq(ids))
      assert Enum.all?(first["data"] ++ second["data"], &(&1["category"] == "account"))

      assert %{"data" => [%{"entityId" => "r1"}]} =
               call(a, token, :get, "/v1/activity?category=reviews") |> json_response(200)

      assert %{"data" => [%{"entityId" => "u2"}]} =
               call(a, token, :get, "/v1/activity?event=user.updated&entityId=u2") |> json_response(200)

      assert %{"data" => rows} = call(a, token, :get, "/v1/activity?event=user.") |> json_response(200)
      assert length(rows) >= 3

      future = DateTime.utc_now() |> DateTime.add(3600) |> DateTime.to_iso8601() |> URI.encode_www_form()
      assert %{"data" => []} = call(a, token, :get, "/v1/activity?from=#{future}") |> json_response(200)

      %{"data" => b_rows} = call(b, ctx.b_token, :get, "/v1/activity?limit=200") |> json_response(200)
      refute Enum.any?(b_rows, &(&1["entityId"] in ["u1", "u2", "u3", "r1"]))

      assert %{"error" => "invalid_cursor"} = call(a, token, :get, "/v1/activity?cursor=nope") |> json_response(400)
    end

    test "needs audit:read", %{a: a, admin: admin} do
      token = api_token(a, admin, ["reviews:read"])
      assert %{"error" => "missing_permission"} = call(a, token, :get, "/v1/activity") |> json_response(403)
    end
  end
end
