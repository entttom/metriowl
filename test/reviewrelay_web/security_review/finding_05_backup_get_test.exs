defmodule ReviewRelayWeb.SecurityReview.Finding05BackupGetTest do
  # Security review finding 5: the database backup is POST only (no secrets in query strings, Origin check).
  use ReviewRelayWeb.ConnCase, async: false

  test "finding 5: GET /api/backup/database does not exist" do
    tenant = TestTenants.a()
    conn = log_in_user(build_conn(), tenant, TestTenants.admin(tenant))

    response =
      get(conn, "/api/backup/database", %{
        "stepUpPassword" => TestTenants.password(),
        "backupPassphrase" => "backup-passphrase-123"
      })

    assert response.status == 404
    refute get_resp_header(response, "content-disposition") |> Enum.any?()
  end

  test "finding 5: a cross-site POST is refused by the Origin check" do
    tenant = TestTenants.a()

    conn =
      build_conn()
      |> log_in_user(tenant, TestTenants.admin(tenant))
      |> put_req_header("origin", "https://evil.example")

    assert post(conn, "/api/backup/database", %{"backupPassphrase" => "backup-passphrase-123"}).status == 403
  end
end
