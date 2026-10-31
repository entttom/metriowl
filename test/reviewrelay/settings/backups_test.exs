defmodule ReviewRelay.Settings.BackupsTest do
  # Ports the backup checks of src/scripts/tenancy-test.ts (bundles → new RVBK1 format) and the recovery-kit checks
  # of src/scripts/security-test.ts (RVSRK1 instead of RRSRK3), plus the external-backup rules of
  # src/lib/external-backup.ts and the restore drill of src/lib/restore-drill.ts.
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.SettingsFixtures
  alias ReviewRelay.Settings.{BackupFormat, ExternalBackup, RestoreDrills, ServerRecovery, TenantExport}

  setup_all do
    warm_tenant_migrations!()
  end

  describe "backup format (tenancy-test: bundles)" do
    test "RVBK1 round trip declares PBKDF2-SHA256 parameters and AES-256-GCM" do
      {:ok, envelope} = BackupFormat.seal("RVBK1", "payload", "passphrase-123456", iterations: 100_000)
      outer = Jason.decode!(envelope)
      assert outer["format"] == "RVBK1"
      assert outer["kdf"] == "pbkdf2-sha256"
      assert outer["kdfParams"] == %{"iterations" => 100_000}
      assert byte_size(Base.decode64!(outer["salt"])) == 16
      assert byte_size(Base.decode64!(outer["iv"])) == 12
      assert {:ok, "payload"} = BackupFormat.open("RVBK1", envelope, "passphrase-123456")
    end

    test "new bundles use the strong default iteration count" do
      assert BackupFormat.iterations() >= 600_000
    end

    test "wrong passphrase, unknown KDF and oversized KDF parameters are rejected (RRBK3 rejection cases)" do
      {:ok, envelope} = BackupFormat.seal("RVBK1", "payload", "passphrase-123456", iterations: 100_000)
      outer = Jason.decode!(envelope)
      assert {:error, :decrypt_failed} = BackupFormat.open("RVBK1", envelope, "wrong-passphrase")

      assert {:error, :invalid_kdf} =
               BackupFormat.open("RVBK1", Jason.encode!(%{outer | "kdf" => "scrypt"}), "passphrase-123456")

      assert {:error, :invalid_kdf} =
               BackupFormat.open(
                 "RVBK1",
                 Jason.encode!(%{outer | "kdfParams" => %{"iterations" => 50_000_000}}),
                 "passphrase-123456"
               )

      assert {:error, :invalid_format} = BackupFormat.open("RVBK1", "not json", "x")
    end

    test "a tenant bundle cannot be opened as a recovery kit (format is authenticated)" do
      {:ok, envelope} = BackupFormat.seal("RVBK1", "payload", "passphrase-123456", iterations: 100_000)
      forged = envelope |> Jason.decode!() |> Map.put("format", "RVSRK1") |> Jason.encode!()
      assert {:error, :unknown_format} = BackupFormat.open("RVSRK1", envelope, "passphrase-123456")
      assert {:error, :decrypt_failed} = BackupFormat.open("RVSRK1", forged, "passphrase-123456")
    end

    test "oversized backups are refused with a bilingual error (tenancy-test: oversized backups refused)" do
      error = TenantExport.too_large(300 * 1024 * 1024)
      assert error.de =~ "Backup abgebrochen"
      assert error.en =~ "restore limit"
    end
  end

  describe "tenant export / import" do
    test "round trip restores every row into a scratch schema" do
      a = TestTenants.a()
      app = app_fixture(a, %{name: "Export App"})
      _review = review_fixture(a, app, %{body: "Unicode ✓ äöü"})
      user_fixture(a, %{email: "export@example.test"})

      {:ok, bundle} = TenantExport.encrypted_bundle(a.id, "export-passphrase-123", iterations: 100_000)
      assert {:ok, %{header: header, tables: tables}} = TenantExport.open_bundle(bundle, "export-passphrase-123")
      assert header["tenantId"] == a.id
      assert header["format"] == "reviewrelay-tenant-backup-v1"
      assert header["encryptionKeyFingerprint"] == ReviewRelay.Crypto.key_fingerprint()
      refute bundle =~ "Export App"

      scratch = Ash.UUID.generate()
      ReviewRelay.Tenancy.create_schema!(scratch)
      assert {:ok, _} = TenantExport.import_tables(scratch, tables)
      counts = TenantExport.row_counts(scratch)
      assert counts["apps"] == header["tables"]["apps"]
      assert counts["reviews"] == header["tables"]["reviews"]
      assert counts["users"] == header["tables"]["users"]

      [restored] = Ash.read!(ReviewRelay.Reviews.Review, ReviewRelay.Tenancy.system_opts(scratch))
      assert restored.body == "Unicode ✓ äöü"
    end

    test "wrong passphrase is rejected with a user error" do
      a = TestTenants.a()
      {:ok, bundle} = TenantExport.encrypted_bundle(a.id, "export-passphrase-123", iterations: 100_000)
      assert {:error, %ReviewRelay.UserError{}} = TenantExport.open_bundle(bundle, "nope")
    end
  end

  describe "restore drill (restore-drill.ts)" do
    test "a drill restores into a scratch schema, compares counts and is audit-logged" do
      a = TestTenants.a()
      app_fixture(a)
      result = RestoreDrills.run(a.id, "test")
      assert result.status == "passed", inspect(result)
      assert result.quick_check =~ "ok"

      [drill] = RestoreDrills.list(a.id)
      assert drill.status == "passed"
      assert drill.backup_label == "test"

      require Ash.Query

      assert [_] =
               ReviewRelay.Accounts.AuditLog
               |> Ash.Query.filter(event == "backup.restore_drill_passed")
               |> Ash.read!(ReviewRelay.Tenancy.system_opts(a.id))

      # Scratch schemas never survive a drill.
      %{rows: rows} =
        ReviewRelay.Repo.query!("SELECT count(*) FROM information_schema.schemata WHERE schema_name LIKE 'tenant\\_%'")

      assert [[2]] = rows
    end

    test "scheduled drill is skipped while the latest drill is younger than 24 h" do
      a = TestTenants.a()
      RestoreDrills.run(a.id, "first")
      assert %{skipped: true} = RestoreDrills.run_scheduled(a.id)
      assert %{skipped: false} = RestoreDrills.run_scheduled(a.id, DateTime.add(DateTime.utc_now(), 2, :day))
    end
  end

  describe "server recovery kit (security-test: RRSRK3 → RVSRK1)" do
    test "kit holds the master key and control tables but never the session secret" do
      {:ok, kit} = ServerRecovery.create_kit("security-test-recovery-passphrase", iterations: 100_000)
      outer = Jason.decode!(kit)
      assert outer["format"] == "RVSRK1"
      assert outer["kdf"] == "pbkdf2-sha256"

      {:ok, %{header: header, tables: tables}} = ServerRecovery.open_kit(kit, "security-test-recovery-passphrase")
      assert header["encryptionKey"] == Base.encode16(ReviewRelay.Crypto.master_key(), case: :lower)
      assert header["encryptionKeyFingerprint"] == ReviewRelay.Crypto.key_fingerprint()
      refute Map.has_key?(header, "sessionSecret")
      {:ok, payload} = BackupFormat.open("RVSRK1", kit, "security-test-recovery-passphrase")
      refute payload =~ ReviewRelay.Crypto.session_secret()
      names = Enum.map(tables, & &1.table)
      assert "tenants" in names
      assert "login_directory" in names
      assert "server_admins" in names
    end

    test "short passphrase, wrong passphrase and oversized parameters are rejected" do
      assert {:error, %ReviewRelay.UserError{en: en}} = ServerRecovery.create_kit("too-short")
      assert en =~ "16 characters"
      {:ok, kit} = ServerRecovery.create_kit("security-test-recovery-passphrase", iterations: 100_000)
      assert {:error, %ReviewRelay.UserError{}} = ServerRecovery.open_kit(kit, "wrong-recovery-passphrase-123")
      outer = Jason.decode!(kit)
      big = Jason.encode!(%{outer | "kdfParams" => %{"iterations" => 2_000_000_000}})
      assert {:error, %ReviewRelay.UserError{}} = ServerRecovery.open_kit(big, "security-test-recovery-passphrase")
    end
  end

  describe "external backup (external-backup.ts)" do
    test "daily/weekly/monthly object names" do
      assert ExternalBackup.retention_names(~U[2026-10-31 12:00:00Z]) == [
               "daily-5.rvbk",
               "weekly-1.rvbk",
               "monthly-9.rvbk"
             ]

      assert ExternalBackup.retention_names(~U[2026-01-05 00:00:00Z]) |> hd() == "daily-0.rvbk"
    end

    test "settings validation: provider, WebDAV endpoint, passphrase; blank secrets keep stored values" do
      a = TestTenants.a()
      actor = admin_actor(a)
      assert {:error, %ReviewRelay.UserError{}} = ExternalBackup.save(a.id, actor, %{enabled: true, provider: "ftp"})
      assert {:error, %ReviewRelay.UserError{}} = ExternalBackup.save(a.id, actor, %{enabled: true, provider: "webdav"})

      assert {:error, %ReviewRelay.UserError{}} =
               ExternalBackup.save(a.id, actor, %{
                 enabled: true,
                 provider: "webdav",
                 endpoint: "https://dav.example.com"
               })

      assert {:error, %ReviewRelay.UserError{}} =
               ExternalBackup.save(a.id, actor, %{enabled: true, provider: "webdav", endpoint: "http://127.0.0.1/dav"})

      {:ok, _} =
        ExternalBackup.save(a.id, actor, %{
          enabled: true,
          provider: "webdav",
          endpoint: "https://dav.example.com/remote",
          prefix: "reviewrelay",
          username: "dav-user",
          password: "dav-pass",
          backup_passphrase: "backup-passphrase-123"
        })

      {:ok, _} =
        ExternalBackup.save(a.id, actor, %{
          enabled: true,
          provider: "webdav",
          endpoint: "https://dav.example.com/remote"
        })

      settings = ExternalBackup.get(a.id)

      assert {:ok, "backup-passphrase-123"} =
               ReviewRelay.Crypto.decrypt_secret(a.id, settings.backup_passphrase_encrypted)

      assert {:ok, "dav-user"} = ReviewRelay.Crypto.decrypt_secret(a.id, settings.username_encrypted)
    end

    test "WebDAV backup uploads three encrypted objects, honours the 23 h rule and passes the restore test" do
      a = TestTenants.a()
      actor = admin_actor(a)
      app_fixture(a)
      store = :ets.new(:dav, [:public, :set])

      {:ok, _} =
        ExternalBackup.save(a.id, actor, %{
          enabled: true,
          provider: "webdav",
          endpoint: "https://dav.example.com/remote",
          prefix: "reviewrelay",
          username: "u",
          password: "p",
          backup_passphrase: "backup-passphrase-123"
        })

      Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
        assert ["Basic " <> _] = Plug.Conn.get_req_header(conn, "authorization")

        case conn.method do
          "PUT" ->
            {:ok, body, conn} = Plug.Conn.read_body(conn, length: 512 * 1024 * 1024)
            :ets.insert(store, {conn.request_path, body})
            Plug.Conn.send_resp(conn, 201, "")

          "GET" ->
            [{_, body}] = :ets.lookup(store, conn.request_path)
            Plug.Conn.send_resp(conn, 200, body)
        end
      end)

      assert {:ok, %{skipped: false, names: names, format: "RVBK1"}} = ExternalBackup.run_backup(a.id, true)
      assert length(names) == 3
      assert [{"/remote/reviewrelay/" <> _, body}] = :ets.lookup(store, "/remote/reviewrelay/" <> hd(names))
      assert Jason.decode!(body)["format"] == "RVBK1"
      assert {:ok, %{skipped: true, reason: "not_due"}} = ExternalBackup.run_backup(a.id, false)

      assert {:ok, %{skipped: false, backup_name: name}} = ExternalBackup.run_restore_test(a.id)
      assert name == hd(names)
      assert ExternalBackup.get(a.id).last_restore_test_at
    end

    test "upload errors are stored in last_error" do
      a = TestTenants.a()
      actor = admin_actor(a)

      {:ok, _} =
        ExternalBackup.save(a.id, actor, %{
          enabled: true,
          provider: "webdav",
          endpoint: "https://dav.example.com/remote",
          backup_passphrase: "backup-passphrase-123"
        })

      Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn -> Plug.Conn.send_resp(conn, 507, "Insufficient Storage") end)
      assert {:error, %ReviewRelay.UserError{en: en}} = ExternalBackup.run_backup(a.id, true)
      assert en =~ "WebDAV PUT 507"
      assert ExternalBackup.get(a.id).last_error =~ "507"
    end

    test "S3 Signature V4 (AWS documentation example values)" do
      uri = URI.parse("https://examplebucket.s3.amazonaws.com/test.txt")

      headers =
        ExternalBackup.sigv4(
          "AKIAIOSFODNN7EXAMPLE",
          "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
          "us-east-1",
          uri,
          "GET",
          nil,
          ~U[2013-05-24 00:00:00Z]
        )

      {"authorization", auth} = List.keyfind(headers, "authorization", 0)
      assert auth =~ "Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request"
      assert auth =~ "SignedHeaders=host;x-amz-content-sha256;x-amz-date"
      assert {"x-amz-content-sha256", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"} in headers
      assert {"x-amz-date", "20130524T000000Z"} in headers
    end
  end

  describe "tenant restore (tenancy-test: tenant restore)" do
    alias ReviewRelay.Settings.TenantRestore

    defp user_exists?(tenant, username) do
      require Ash.Query

      ReviewRelay.Accounts.User
      |> Ash.Query.filter(username == ^username)
      |> Ash.exists?(ReviewRelay.Tenancy.system_opts(tenant.id))
    end

    test "round trip replaces the data and rebuilds the login directory; users without email are skipped" do
      a = TestTenants.a()
      user_fixture(a, %{username: "carol", email: "carol@restore.test"})
      user_fixture(a, %{username: "noemail", email: nil})
      {:ok, bundle} = TenantExport.encrypted_bundle(a.id, "restore-passphrase-123", iterations: 100_000)

      require Ash.Query

      ReviewRelay.Accounts.User
      |> Ash.Query.filter(username == "carol")
      |> Ash.read_one!(ReviewRelay.Tenancy.system_opts(a.id))
      |> Ash.destroy!(ReviewRelay.Tenancy.system_opts(a.id))

      ReviewRelay.LoginDirectory.remove(a.id, "irrelevant")
      user_fixture(a, %{username: "after-backup", email: "after@restore.test"})

      test_pid = self()

      assert {:ok, %{tenant_id: tid, warnings: warnings}} =
               TenantRestore.restore(bundle, "restore-passphrase-123", warn: &send(test_pid, {:warn, &1}))

      assert tid == a.id
      assert user_exists?(a, "carol")
      refute user_exists?(a, "after-backup")
      assert Enum.any?(warnings, &(&1 =~ "noemail"))
      assert_received {:warn, _}
      assert [%{tenant_id: ^tid}] = ReviewRelay.LoginDirectory.candidates("carol@restore.test")
      assert ReviewRelay.LoginDirectory.candidates("after@restore.test") == []
    end

    test "aborts on a cross-tenant email conflict and leaves the live data untouched" do
      a = TestTenants.a()
      b = TestTenants.b()
      dave = user_fixture(a, %{username: "dave", email: "dave@restore.test"})
      {:ok, bundle} = TenantExport.encrypted_bundle(a.id, "restore-passphrase-123", iterations: 100_000)

      Ash.destroy!(dave, ReviewRelay.Tenancy.system_opts(a.id))
      ReviewRelay.LoginDirectory.remove(a.id, dave.id)
      user_fixture(a, %{username: "after-backup", email: "after2@restore.test"})
      user_fixture(b, %{username: "dave-b", email: "dave@restore.test"})

      assert {:error, %ReviewRelay.UserError{en: en}} = TenantRestore.restore(bundle, "restore-passphrase-123")
      assert en =~ "another tenant"
      assert user_exists?(a, "after-backup")
      refute user_exists?(a, "dave")
    end

    test "wrong passphrase is rejected before anything changes" do
      a = TestTenants.a()
      {:ok, bundle} = TenantExport.encrypted_bundle(a.id, "restore-passphrase-123", iterations: 100_000)
      assert {:error, %ReviewRelay.UserError{}} = TenantRestore.restore(bundle, "wrong-backup-passphrase")
    end
  end
end
