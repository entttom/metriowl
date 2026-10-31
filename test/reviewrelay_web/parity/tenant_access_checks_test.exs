defmodule ReviewRelayWeb.Parity.TenantAccessChecksTest do
  # Ports of src/scripts/review-regression-test.ts cases without an ExUnit test so far: :169-180 passkey options do not
  # leak account existence or ids (tenant and server), :317-327 a disabled tenant rejects sessions, API tokens and MCP
  # and re-enabling restores access.
  use ReviewRelayWeb.ConnCase, async: false

  import ReviewRelay.PublicFixtures

  alias ReviewRelay.Auth.Tokens

  defp json_post(conn, path, body) do
    conn |> put_req_header("content-type", "application/json") |> post(path, Jason.encode!(body))
  end

  describe "review-regression-test.ts:169-180: passkey options" do
    test "unknown tenant accounts get decoy options without ids; a tampered handle is rejected" do
      payload =
        build_conn() |> json_post("/api/auth/passkey/options", %{email: "nobody@example.com"}) |> json_response(200)

      assert is_binary(payload["options"]["challenge"])
      refute Map.has_key?(payload, "tenantId") or Map.has_key?(payload, "userId")
      assert Tokens.decode_passkey_login_handle(payload["challengeId"]) == :decoy
      assert Tokens.decode_passkey_login_handle(payload["challengeId"] <> "x") == nil
    end

    test "server passkey options look the same for an existing admin without passkey and an unknown email" do
      admin = ReviewRelay.Fixtures.Auth.server_admin_fixture(%{email: "root@example.com"})

      shapes =
        for email <- [to_string(admin.email), "ghost@example.com"] do
          payload =
            build_conn() |> json_post("/api/auth/server-passkey/options", %{email: email}) |> json_response(200)

          assert Tokens.decode_server_passkey_login_handle(payload["challengeId"]) == :decoy
          assert length(payload["options"]["allowCredentials"]) == 1
          {Map.keys(payload) |> Enum.sort(), Map.keys(payload["options"]) |> Enum.sort()}
        end

      assert [same, same] = shapes
    end
  end

  test "review-regression-test.ts:317-327: a disabled tenant rejects sessions, API tokens and MCP; re-enabling restores" do
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    token = api_token(tenant, admin, ["reviews:read", "analytics:read"])
    session = log_in_user(build_conn(), tenant, admin)

    mcp = fn ->
      build_conn()
      |> api_headers(tenant, token)
      |> json_post("/api/mcp", %{jsonrpc: "2.0", id: 1, method: "tools/list"})
    end

    api = fn -> build_conn() |> api_headers(tenant, token) |> get("/api/v1/reviews") end

    assert get(session, "/reviews").status == 200
    assert api.().status == 200
    assert mcp.().status == 200

    {:ok, disabled} = ReviewRelay.Tenants.set_enabled(tenant, false)

    assert redirected_to(get(session, "/reviews")) =~ "/login"
    assert api.().status == 401
    assert mcp.().status == 401

    {:ok, _} = ReviewRelay.Tenants.set_enabled(disabled, true)

    assert get(log_in_user(build_conn(), tenant, admin), "/reviews").status == 200
    assert api.().status == 200
    assert mcp.().status == 200
  end
end
