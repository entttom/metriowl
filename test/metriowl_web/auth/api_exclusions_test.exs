defmodule MetriOwlWeb.Auth.APIExclusionsTest do
  @moduledoc """
  Task 11.5: functions that stay out of the API. For server administration, runtime settings, first setup, backups,
  backup settings, restore, own sign-in data (password, 2FA, passkeys, sessions), OAuth consent, the GitHub App
  registration, demo mode and audio transcription there is neither a REST endpoint (404, even with every
  permission) nor an MCP tool.
  """
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.PublicFixtures

  alias MetriOwl.Public.{Operation, Operations}

  # Path segments that would only belong to an excluded function.
  @segments ~w(backup backups restore restore-check restore-drills recovery recovery-kit server runtime setup password
               passwords passkey passkeys totp 2fa mfa two-factor consent github-app demo demo-mode transcription
               transcribe)
  @names ~r/(backup|recovery|tenant_restore|restore_(drill|check)|(^|_)server(_|$)|runtime|password|passkey|totp|mfa|two_factor|consent|github_app_(register|manifest)|demo|transcri)/

  @paths [
    "/v1/backups",
    "/v1/backup",
    "/v1/backup/database",
    "/v1/backups/external",
    "/v1/settings/backups",
    "/v1/restore",
    "/v1/restore-check",
    "/v1/settings/restore",
    "/v1/server",
    "/v1/server/tenants",
    "/v1/server/ai",
    "/v1/server/recovery/export",
    "/v1/runtime",
    "/v1/setup",
    "/v1/security/password",
    "/v1/security/totp",
    "/v1/security/passkeys",
    "/v1/security/sessions",
    "/v1/me/password",
    "/v1/me/sessions",
    "/v1/oauth/consent",
    "/v1/github-app/register",
    "/v1/github-app/manifest/callback",
    "/v1/demo",
    "/v1/demo-mode",
    "/v1/diagnostics/transcription",
    "/v1/ai/transcription"
  ]

  test "no REST endpoint, even for a token with every permission" do
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    open_matrix!(tenant)
    expires = DateTime.add(DateTime.utc_now(), 86_400, :second)

    for path <- @paths,
        # A fresh token per path stays below the write limit per credential.
        token = api_token(tenant, admin, MetriOwl.Auth.Permissions.names(), %{expires_at: expires}),
        method <- ~w(GET POST PUT PATCH DELETE) do
      conn =
        build_conn()
        |> api_headers(tenant, token)
        |> put_req_header("content-type", "application/json")
        |> dispatch(MetriOwlWeb.Endpoint, method, "/api" <> path, if(method in ["GET", "DELETE"], do: nil, else: "{}"))

      assert conn.status == 404, "#{method} #{path} answered #{conn.status}"
      assert %{"error" => "not_found"} = Jason.decode!(conn.resp_body)
    end
  end

  test "no operation or MCP tool for an excluded function" do
    for op <- Operations.all() do
      refute Regex.match?(@names, op.name), "#{op.name} looks like an excluded function"

      for segment <- Operation.segments(op) do
        refute segment in @segments, "#{op.name} (#{op.path}) has the excluded path segment #{segment}"
      end
    end

    tenant = TestTenants.a()
    token = full_token(tenant, TestTenants.admin(tenant))

    tools =
      build_conn()
      |> api_headers(tenant, token)
      |> put_req_header("content-type", "application/json")
      |> post("/api/mcp", Jason.encode!(%{jsonrpc: "2.0", id: 1, method: "tools/list"}))
      |> json_response(200)
      |> get_in(["result", "tools"])
      |> Enum.map(& &1["name"])

    assert tools != []
    assert Enum.filter(tools, &Regex.match?(@names, &1)) == []
  end
end
