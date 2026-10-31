defmodule ReviewRelay.Settings.ReleaseRestoreTest do
  # Production restore commands (`bin/restore-server`, `bin/restore-tenant`, `bin/db-check` → ReviewRelay.Release):
  # ports of src/scripts/server-recovery-restore.ts, tenant-backup-restore.ts and db-check.ts, plus the
  # "server recovery restore" case of src/scripts/security-test.ts:199-218.
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.SettingsFixtures

  alias ReviewRelay.Release
  alias ReviewRelay.Settings.{DbCheck, ServerRecovery, TenantExport}

  @tenant_pass "restore-passphrase-123"
  @kit_pass "security-test-recovery-passphrase"

  setup_all do
    warm_tenant_migrations!()
  end

  defp log_to(pid), do: &send(pid, {:log, &1})

  defp opts(dir, extra),
    do: Keyword.merge([started: true, data_dir: dir, safety_dir: Path.join(dir, "safety"), log: log_to(self())], extra)

  defp write!(dir, name, data) do
    path = Path.join(dir, name)
    File.write!(path, data)
    path
  end

  defp tenant_name(tenant), do: ReviewRelay.Tenants.get(tenant.id) |> elem(1) |> Map.fetch!(:name)

  defp rename_tenant(tenant, name) do
    ReviewRelay.Repo.query!("UPDATE public.tenants SET name = $1 WHERE id = $2", [name, tenant.id])
  end

  describe "bin/restore-tenant (tenant-backup-restore.ts)" do
    @describetag :tmp_dir

    test "refuses without --confirm-restore, without passphrase and with a wrong usage", %{tmp_dir: dir} do
      path = write!(dir, "a.rvbk", "x")

      assert {:error, message} = Release.restore_tenant([path], opts(dir, passphrase: @tenant_pass))
      assert message =~ "--confirm-restore"

      assert {:error, message} =
               Release.restore_tenant([path, "--confirm-restore"], opts(dir, passphrase: ""))

      assert message =~ "REVIEWRELAY_BACKUP_PASSPHRASE"

      assert {:error, "Usage: " <> _} =
               Release.restore_tenant(["--confirm-restore"], opts(dir, passphrase: @tenant_pass))

      assert {:error, "Cannot read" <> _} =
               Release.restore_tenant(
                 [Path.join(dir, "missing.rvbk"), "--confirm-restore"],
                 opts(dir, passphrase: @tenant_pass)
               )
    end

    test "restores the backup, writes an encrypted safety copy of the replaced data first", %{tmp_dir: dir} do
      a = TestTenants.a()
      user_fixture(a, %{username: "erin", email: "erin@restore.test"})
      {:ok, bundle} = TenantExport.encrypted_bundle(a.id, @tenant_pass, iterations: 100_000)
      path = write!(dir, "a.rvbk", bundle)
      user_fixture(a, %{username: "after-backup", email: "after3@restore.test"})

      assert :ok = Release.restore_tenant([path, "--confirm-restore"], opts(dir, passphrase: @tenant_pass))

      assert_received {:log, "Existing tenant data copied to " <> safety}
      assert_received {:log, "Tenant " <> _}
      assert File.stat!(safety).mode |> Bitwise.band(0o777) == 0o600
      {:ok, %{tables: tables}} = TenantExport.open_bundle(File.read!(safety), @tenant_pass)
      users = Enum.find(tables, &(&1.table == "users"))
      assert Enum.any?(users.rows, &("after-backup" in &1))

      usernames =
        ReviewRelay.Accounts.User |> Ash.read!(ReviewRelay.Tenancy.system_opts(a.id)) |> Enum.map(& &1.username)

      assert "erin" in usernames
      refute "after-backup" in usernames
      assert [%{user_id: _}] = ReviewRelay.LoginDirectory.candidates("erin@restore.test")
    end

    test "tenancy-test.ts:122-135: a login-directory failure rolls the tenant data back (nothing changed)",
         %{tmp_dir: dir} do
      a = TestTenants.a()
      b = TestTenants.b()
      frank = user_fixture(a, %{username: "frank", email: "frank@restore.test"})
      {:ok, bundle} = TenantExport.encrypted_bundle(a.id, @tenant_pass, iterations: 100_000)
      path = write!(dir, "a.rvbk", bundle)
      Ash.destroy!(frank, ReviewRelay.Tenancy.system_opts(a.id))
      ReviewRelay.LoginDirectory.remove(a.id, frank.id)
      user_fixture(a, %{username: "kept", email: "kept@restore.test"})
      user_fixture(b, %{username: "frank-b", email: "frank@restore.test"})

      assert {:error, message} =
               Release.restore_tenant([path, "--confirm-restore"], opts(dir, passphrase: @tenant_pass))

      assert message =~ "another tenant"

      usernames =
        ReviewRelay.Accounts.User |> Ash.read!(ReviewRelay.Tenancy.system_opts(a.id)) |> Enum.map(& &1.username)

      assert "kept" in usernames
      refute "frank" in usernames
      assert [%{tenant_id: tid}] = ReviewRelay.LoginDirectory.candidates("kept@restore.test")
      assert tid == a.id
    end
  end

  describe "bin/restore-server (server-recovery-restore.ts, security-test.ts:199-218)" do
    @describetag :tmp_dir

    test "restores the control tables, installs the key file, invalidates file-managed sessions, keeps a safety kit",
         %{tmp_dir: dir} do
      a = TestTenants.a()
      original = tenant_name(a)
      {:ok, kit} = ServerRecovery.create_kit(@kit_pass, iterations: 100_000)
      path = write!(dir, "server.rvsrk", kit)
      session_file = write!(dir, ReviewRelay.RuntimeSecrets.session_file(), "old-session-secret-value-123456\n")
      rename_tenant(a, "Changed after the kit")

      assert :ok =
               Release.restore_server(
                 [path, "--confirm-restore"],
                 opts(dir, passphrase: @kit_pass)
                 |> Keyword.put(:log, log_to(self()))
               )

      assert tenant_name(a) == original
      key = dir |> Path.join(ReviewRelay.RuntimeSecrets.key_file()) |> File.read!() |> String.trim()
      assert key == Base.encode16(ReviewRelay.Crypto.master_key(), case: :lower)
      assert File.stat!(Path.join(dir, ReviewRelay.RuntimeSecrets.key_file())).mode |> Bitwise.band(0o777) == 0o600
      refute File.exists?(session_file)

      assert_received {:log, "Existing control data copied to " <> safety}
      {:ok, %{tables: tables}} = ServerRecovery.open_kit(File.read!(safety), @kit_pass)
      tenants = Enum.find(tables, &(&1.table == "tenants"))
      assert Enum.any?(tenants.rows, &("Changed after the kit" in &1))
      assert_received {:log, "Server recovery restored from kit created " <> _}
    end

    test "an APP_ENCRYPTION_KEY that differs from the kit aborts before anything changes", %{tmp_dir: dir} do
      a = TestTenants.a()
      {:ok, kit} = ServerRecovery.create_kit(@kit_pass, iterations: 100_000)
      rename_tenant(a, "Changed after the kit")

      assert {:error, %ReviewRelay.UserError{en: en}} =
               ServerRecovery.restore(kit, @kit_pass, data_dir: dir, env_key: String.duplicate("ab", 32))

      assert en =~ "does not match recovery kit"
      assert tenant_name(a) == "Changed after the kit"
      refute File.exists?(Path.join(dir, ReviewRelay.RuntimeSecrets.key_file()))
    end

    test "matching environment key: no key file, environment-managed session secret is reported", %{tmp_dir: dir} do
      {:ok, kit} = ServerRecovery.create_kit(@kit_pass, iterations: 100_000)
      key = Base.encode16(ReviewRelay.Crypto.master_key(), case: :upper)

      assert {:ok, %{key_installed?: false, session_env_managed?: true, safety_copy: nil}} =
               ServerRecovery.restore(kit, @kit_pass, data_dir: dir, env_key: key, env_session: "x" <> key)

      refute File.exists?(Path.join(dir, ReviewRelay.RuntimeSecrets.key_file()))
    end

    test "wrong passphrase and missing --confirm-restore change nothing", %{tmp_dir: dir} do
      {:ok, kit} = ServerRecovery.create_kit(@kit_pass, iterations: 100_000)
      path = write!(dir, "server.rvsrk", kit)

      assert {:error, _} =
               Release.restore_server([path, "--confirm-restore"], opts(dir, passphrase: "wrong-recovery-passphrase"))

      assert {:error, message} = Release.restore_server([path], opts(dir, passphrase: @kit_pass))
      assert message =~ "--confirm-restore"
      refute File.exists?(Path.join(dir, ReviewRelay.RuntimeSecrets.key_file()))
    end
  end

  describe "bin/db-check (db-check.ts)" do
    test "migrations of every schema and a consistent login directory of tenant A and B" do
      {_ok?, reports} = DbCheck.run()
      assert %{scope: "control", ok: true, pending: []} = Enum.find(reports, &(&1.scope == "control"))

      for slug <- ["tenant-a", "tenant-b"] do
        report = Enum.find(reports, &(&1[:tenant] == slug))
        assert %{ok: true, pending: [], missing_tables: [], missing_triggers: []} = report
        assert %{ok: true, missing_or_stale: [], extra: [], unresolved: []} = report.login_directory
      end

      assert Release.check(started: true, log: log_to(self()))
      assert_received {:log, json}
      assert %{"scope" => "control"} = Jason.decode!(json)
    end

    test "missing, stale and extra login-directory entries and users without email are reported" do
      a = TestTenants.a()
      gina = user_fixture(a, %{username: "gina", email: "gina@check.test"})
      ReviewRelay.LoginDirectory.remove(a.id, gina.id)
      noemail = user_fixture(a, %{username: "nomail", email: nil})
      ReviewRelay.LoginDirectory.upsert(a.id, "deleted-user", "ghost@check.test", true)

      report = DbCheck.login_directory_report(a.id)
      refute report.ok
      assert gina.id in report.missing_or_stale
      assert gina.id in report.unresolved
      assert noemail.id in report.missing_email
      assert "deleted-user" in report.extra

      {ok?, reports} = DbCheck.run()
      refute ok?
      refute Enum.find(reports, &(&1[:tenant] == "tenant-a")).ok
    end

    test "disabled tenants are skipped" do
      {:ok, _} = ReviewRelay.Tenants.set_enabled(TestTenants.b(), false)
      {_ok?, reports} = DbCheck.run()
      assert %{enabled: false, skipped: true} = Enum.find(reports, &(&1[:tenant] == "tenant-b"))
    end
  end
end
