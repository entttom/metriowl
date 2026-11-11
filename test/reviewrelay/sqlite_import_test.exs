defmodule ReviewRelay.SQLiteImportTest do
  # mix reviewrelay.import_sqlite: SQLite fixtures written with exqlite, with hashes and secrets produced by the
  # Node.js algorithms (src/lib/crypto.ts, src/lib/passwords.ts) under the key 0011…eeff.
  use ReviewRelay.DataCase, async: false

  alias Exqlite.Sqlite3
  alias ReviewRelay.Auth.{Login, Session}
  alias ReviewRelay.{Crypto, LoginDirectory, Repo, SQLiteImport, Tenancy}

  @moduletag :tmp_dir

  @node_key "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"
  @tenant_id "639e65cd-3462-4f74-b0f3-8fdd78c6b614"
  @prefix "tenant_639e65cd_3462_4f74_b0f3_8fdd78c6b614"
  @tenant_secret "v2t.PCIzKkrrDfiFRrAk.dDZ_6dI6JX5YQZiRaMBuYA.ZqG__wJ1j_WPP3tL8Xakxll38CUs"
  @control_secret "v2c.0quD5gKoRPfs-XS1.ZcLWZdscqrE4og3ElfnxYQ.8lIDmcU2W30C7lT3vgw"
  @password "correct horse battery staple"
  @scrypt2 "scrypt2$131072$8$1$320317a115a1767b88db206b46bd6fc8$62f188120235306191c0c0d361c95a90d2a093f30c285f7c593c8c1ae18bbc5aafc23c4eee1e4cb93d5108201f93e7f6e735763329443693d5aab3e17c95ed49"
  @legacy "scrypt$2471e340321abd125d45102cad16e4be$00566843e6e7077d711d65a6bd973bbebbde87109a927a90931f9ef0b4017e0e56876b2e0b93b87e8428941118c87caf48dfe92d10c73c32e78c1ed0c0c880ee"
  @ts "2026-07-05T20:01:39.878Z"

  defp new_key do
    original = Application.get_env(:reviewrelay, :encryption_key)
    Application.put_env(:reviewrelay, :encryption_key, :crypto.strong_rand_bytes(32))
    on_exit(fn -> Application.put_env(:reviewrelay, :encryption_key, original) end)
  end

  defp import!(dir, opts \\ []) do
    parent = self()
    collect = fn line -> send(parent, {:import_line, line}) end

    case SQLiteImport.run(Keyword.merge([data_dir: dir, log: collect, warn: &collect.("warning: " <> &1)], opts)) do
      {:ok, report} -> report
      {:error, message} -> flunk("import failed: #{message}")
    end
  end

  defp lines do
    receive do
      {:import_line, line} -> [line | lines()]
    after
      0 -> []
    end
  end

  defp tenant_rows(table, columns) do
    from(t in table, select: map(t, ^columns), order_by: t.id) |> Repo.all(prefix: @prefix)
  end

  # ------------------------------------------------------------------------------------------------ fixtures

  defp node_data_dir!(dir, opts \\ []) do
    File.mkdir_p!(Path.join(dir, "tenants"))
    File.write!(Path.join(dir, "reviewrelay-encryption.key"), @node_key <> "\n")
    File.write!(Path.join(dir, "reviewrelay-session.secret"), "node-session-secret-not-imported\n")

    write_db!(Path.join(dir, "reviewrelay-control.db"), [
      {"control_schema_version", [[id: 1, version: 7, updated_at: @ts]]},
      {"tenants",
       [[id: @tenant_id, slug: "imported", name: "Imported Workspace", enabled: 1, created_at: @ts, updated_at: @ts]]},
      {"server_admins",
       [
         [
           id: "sa-1",
           username: "server-admin",
           display_name: "Server Administrator",
           email: "server-admin@imported.test",
           password_hash: @scrypt2,
           enabled: 1,
           totp_enabled: 0,
           totp_secret_encrypted: @control_secret,
           created_at: @ts,
           updated_at: @ts
         ]
       ]},
      {"control_audit_log",
       [[id: "cal-1", server_admin_id: "sa-1", tenant_id: @tenant_id, action: "tenant.created", created_at: @ts]]},
      {"login_directory",
       [
         [tenant_id: @tenant_id, user_id: "u-admin", email_digest: "node-digest-1", enabled: 1, updated_at: @ts],
         [tenant_id: @tenant_id, user_id: "u-editor", email_digest: "node-digest-2", enabled: 1, updated_at: @ts]
       ]}
    ])

    write_db!(Path.join([dir, "tenants", @tenant_id <> ".db"]), [
      {"schema_version", [[id: 1, version: 42, created_at: @ts, updated_at: @ts]]},
      {"users",
       [
         [
           id: "u-admin",
           username: "admin",
           display_name: "Imported Admin",
           email: "admin@imported.test",
           password_hash: @scrypt2,
           role: "admin",
           enabled: 1,
           access_all_apps: 1,
           totp_enabled: 0,
           recovery_codes_json: ~s({"pendingEncrypted":"#{@tenant_secret}"}),
           created_at: @ts,
           updated_at: "2026-07-05 20:01:39"
         ],
         [
           id: "u-editor",
           username: "editor",
           display_name: "Imported Editor",
           email: "editor@imported.test",
           password_hash: @legacy,
           role: "editor",
           enabled: 1,
           access_all_apps: 1,
           totp_enabled: 0,
           recovery_codes_json: nil,
           created_at: @ts,
           updated_at: @ts
         ]
       ]},
      # legacy_column does not exist in Postgres: skipped with a warning.
      {"apps",
       Keyword.get(opts, :apps, [
         [id: "app-1", name: "Imported App", legacy_column: "dropped", created_at: @ts, updated_at: @ts]
       ])},
      {"app_store_connections",
       [
         [
           id: "asc-1",
           name: "Imported connection",
           key_id: "KEY123",
           private_key_encrypted: @tenant_secret,
           created_at: @ts,
           updated_at: @ts
         ]
       ]},
      {"reviews",
       [
         [
           id: "r-1",
           app_id: "app-1",
           apple_review_id: "apple-1",
           rating: 1,
           title: "Crash",
           body: "Imported review body äöü",
           status: "new",
           edit_version: 5,
           created_at: @ts,
           updated_at: @ts
         ],
         [
           id: "r-2",
           app_id: "app-1",
           apple_review_id: "apple-2",
           rating: 5,
           body: "Second review",
           status: "published",
           edit_version: 2,
           created_at: @ts,
           updated_at: @ts
         ]
       ]},
      # d-2 comes first and points at d-1 (self-reference to a later row). d-1 is version 1 with source "unknown":
      # the insert trigger would renumber it to 3 and set the source, unless the triggers are disabled.
      {"review_drafts",
       [
         [
           id: "d-2",
           review_id: "r-1",
           body: "Second draft",
           status: "draft",
           version_number: 2,
           parent_draft_id: "d-1",
           source: "ai_web",
           created_at: @ts,
           updated_at: @ts
         ],
         [
           id: "d-1",
           review_id: "r-1",
           body: "First draft",
           status: "draft",
           version_number: 1,
           parent_draft_id: nil,
           source: "unknown",
           created_at: @ts,
           updated_at: @ts
         ]
       ]},
      {"review_notes",
       [
         [
           id: "n-1",
           review_id: "r-1",
           user_id: "u-admin",
           body: "@editor please check",
           created_at: @ts,
           updated_at: @ts
         ]
       ]}
      | Keyword.get(opts, :extra_tables, [])
    ])

    dir
  end

  defp write_db!(path, tables) do
    {:ok, conn} = Sqlite3.open(path)

    for {table, rows} <- tables do
      columns = rows |> Enum.flat_map(&Keyword.keys/1) |> Enum.uniq()
      names = Enum.join(columns, ", ")
      :ok = Sqlite3.execute(conn, "CREATE TABLE #{table} (#{names})")

      for row <- rows do
        marks = Enum.map_join(columns, ", ", fn _ -> "?" end)
        {:ok, stmt} = Sqlite3.prepare(conn, "INSERT INTO #{table} (#{names}) VALUES (#{marks})")
        :ok = Sqlite3.bind(stmt, Enum.map(columns, &Keyword.get(row, &1)))
        :done = Sqlite3.step(conn, stmt)
        :ok = Sqlite3.release(conn, stmt)
      end
    end

    :ok = Sqlite3.close(conn)
  end

  # ------------------------------------------------------------------------------------------------ tests

  test "imports a Node.js data directory completely, re-encrypts secrets and is idempotent", %{tmp_dir: tmp} do
    new_key()
    dir = node_data_dir!(tmp)

    report = import!(dir)
    output = lines()

    # Row counts: every imported table matches (control tables count the imported rows only).
    assert Enum.all?(report.counts, &(&1.sqlite == &1.postgres))
    counts = Map.new(report.counts, &{{&1.scope, &1.table}, &1.sqlite})
    assert counts[{"public", "tenants"}] == 1
    assert counts[{"public", "login_directory"}] == 2
    assert counts[{@tenant_id, "review_drafts"}] == 2
    refute Map.has_key?(counts, {"public", "control_schema_version"})
    refute Map.has_key?(counts, {@tenant_id, "schema_version"})
    assert report.inserted[@tenant_id] == 9
    assert report.inserted["public"] == 5
    assert Enum.any?(output, &(&1 =~ "apps: column(s) legacy_column do not exist in Postgres"))
    assert Enum.any?(output, &(&1 =~ "all counts match"))

    # Tenant row: enabled again after the data import, ids kept.
    {:ok, tenant} = ReviewRelay.Tenants.get(@tenant_id)
    assert tenant.enabled
    assert to_string(tenant.slug) == "imported"

    # Secrets: decrypted with the Node key, encrypted with the current key (also inside JSON).
    [conn] = tenant_rows("app_store_connections", [:id, :private_key_encrypted])
    refute conn.private_key_encrypted == @tenant_secret
    assert {:ok, "sk-test-secret-äöü"} = Crypto.decrypt_secret(@tenant_id, conn.private_key_encrypted)

    [admin_row | _] = tenant_rows("users", [:id, :recovery_codes_json, :enabled, :updated_at])
    %{"pendingEncrypted" => pending} = Jason.decode!(admin_row.recovery_codes_json)
    assert {:ok, "sk-test-secret-äöü"} = Crypto.decrypt_secret(@tenant_id, pending)
    assert admin_row.enabled == true
    assert admin_row.updated_at == ~N[2026-07-05 20:01:39.000000]

    [sa] = from(s in "server_admins", where: s.id == "sa-1", select: s.totp_secret_encrypted) |> Repo.all()
    assert {:ok, "control-secret"} = Crypto.decrypt_control_secret(sa)

    # Login directory: digests recomputed with the current key.
    digests =
      from(l in "login_directory", where: l.tenant_id == ^@tenant_id, select: {l.user_id, l.email_digest})
      |> Repo.all()
      |> Map.new()

    assert digests["u-admin"] == LoginDirectory.digest("admin@imported.test")
    assert digests["u-editor"] == LoginDirectory.digest("editor@imported.test")

    # Triggers did not alter the imported rows, the self-reference is restored, and the triggers are back on.
    drafts = tenant_rows("review_drafts", [:id, :version_number, :source, :parent_draft_id]) |> Map.new(&{&1.id, &1})
    assert %{version_number: 1, source: "unknown", parent_draft_id: nil} = drafts["d-1"]
    assert %{version_number: 2, source: "ai_web", parent_draft_id: "d-1"} = drafts["d-2"]
    assert [%{edit_version: 5}, %{edit_version: 2}] = tenant_rows("reviews", [:id, :edit_version])

    %{rows: triggers} =
      Repo.query!(
        "SELECT t.tgenabled FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = $1 AND NOT t.tgisinternal",
        [@prefix]
      )

    assert length(triggers) == 3
    assert Enum.all?(triggers, &(&1 == ["O"]))

    # Second run: nothing inserted, nothing changed, counts still equal.
    snapshot = {tenant_rows("app_store_connections", [:private_key_encrypted]), digests}
    report2 = import!(dir)
    assert report2.inserted == %{"public" => 0, @tenant_id => 0}
    assert Enum.all?(report2.counts, &(&1.sqlite == &1.postgres))
    assert snapshot == {tenant_rows("app_store_connections", [:private_key_encrypted]), digests}
  end

  test "imported scrypt passwords sign in and are rehashed to Argon2id", %{tmp_dir: tmp} do
    new_key()
    import!(node_data_dir!(tmp))

    # Wrong password: rejected, hash unchanged.
    assert {:error, :invalid} = Login.tenant("admin@imported.test", "wrong password 123", "127.0.0.1")

    assert [%{password_hash: @scrypt2} | _] = tenant_rows("users", [:id, :password_hash])

    # scrypt2 hash (tenant admin): session, then Argon2id.
    assert {:session, @tenant_id, user} = Login.tenant("admin@imported.test", @password, "127.0.0.1")
    assert "$argon2id$" <> _ = user.password_hash
    session = Session.new_tenant_session(@tenant_id, user.id)
    assert {:ok, {:tenant, _tenant, %{id: "u-admin"}}} = Session.verify(session)
    assert {:session, @tenant_id, _} = Login.tenant("admin@imported.test", @password, "127.0.0.1")

    # Legacy scrypt hash (editor).
    assert {:session, @tenant_id, editor} = Login.tenant("editor@imported.test", @password, "127.0.0.1")
    assert "$argon2id$" <> _ = editor.password_hash

    # Server administrator (control database).
    assert {:session, admin} = Login.server("server-admin@imported.test", @password, "127.0.0.1")
    assert "$argon2id$" <> _ = admin.password_hash
    assert {:ok, {:server, %{id: "sa-1"}}} = Session.verify(Session.new_server_session("sa-1"))
  end

  test "imported data stays inside its tenant (cross-tenant isolation)", %{tmp_dir: tmp} do
    import!(node_data_dir!(tmp))
    a = TestTenants.a()
    {:ok, imported} = ReviewRelay.Tenants.get(@tenant_id)

    imported_admin = Ash.get!(ReviewRelay.Accounts.User, "u-admin", Tenancy.system_opts(@tenant_id))
    admin_a = TestTenants.admin(a)
    review_a = review_fixture(a, app_fixture(a), %{body: "Tenant A only"})

    assert ["r-1", "r-2"] =
             ReviewRelay.Reviews.Review |> Ash.read!(as(imported, imported_admin)) |> Enum.map(& &1.id) |> Enum.sort()

    assert [review_a.id] == ReviewRelay.Reviews.Review |> Ash.read!(as(a, admin_a)) |> Enum.map(& &1.id)

    # An actor of one tenant against the other tenant's schema sees nothing (policy filter or error).
    cross = fn actor, tenant_id ->
      case Ash.read(ReviewRelay.Reviews.Review, actor: actor, tenant: Tenancy.prefix(tenant_id)) do
        {:ok, rows} -> rows
        {:error, _} -> []
      end
    end

    assert [] == cross.(actor(imported, imported_admin), a.id)
    assert [] == cross.(actor(a, admin_a), @tenant_id)

    # The imported secret is bound to its tenant key.
    [conn] = tenant_rows("app_store_connections", [:id, :private_key_encrypted])
    assert {:error, _} = Crypto.decrypt_secret(a.id, conn.private_key_encrypted)
  end

  test "with the same encryption key secrets are copied unchanged", %{tmp_dir: tmp} do
    assert Crypto.master_key() == Base.decode16!(@node_key, case: :lower)
    import!(node_data_dir!(tmp))
    assert [%{private_key_encrypted: @tenant_secret}] = tenant_rows("app_store_connections", [:private_key_encrypted])
  end

  test "a row count difference fails the import", %{tmp_dir: tmp} do
    dir = node_data_dir!(tmp)
    import!(dir)

    Repo.insert_all("review_notes", [[id: "n-extra", review_id: "r-1", user_id: "u-admin", body: "added later"]],
      prefix: @prefix
    )

    assert {:error, message} = SQLiteImport.run(data_dir: dir, log: fn _ -> :ok end)
    assert message =~ "#{@tenant_id}.review_notes (SQLite 1, Postgres 2)"
  end

  test "apps without, with empty or with distinct Google Play package names import fine", %{tmp_dir: tmp} do
    apps =
      for {id, package} <- [{"app-1", nil}, {"app-2", ""}, {"app-3", ""}, {"app-4", "com.example.a"}],
          do: [id: id, name: "App #{id}", google_package_name: package, created_at: @ts, updated_at: @ts]

    report = import!(node_data_dir!(tmp, apps: apps))
    assert Enum.all?(report.counts, &(&1.sqlite == &1.postgres))

    assert [nil, "", "", "com.example.a"] ==
             "apps" |> tenant_rows([:id, :google_package_name]) |> Enum.map(& &1.google_package_name)
  end

  test "apps sharing a Google Play package name fail the import before anything is written", %{tmp_dir: tmp} do
    apps =
      for {id, package} <- [{"app-1", "com.example.dup"}, {"app-2", "COM.Example.Dup"}, {"app-3", "com.example.ok"}],
          do: [id: id, name: "App #{id}", google_package_name: package, created_at: @ts, updated_at: @ts]

    assert {:error, message} = SQLiteImport.run(data_dir: node_data_dir!(tmp, apps: apps), log: fn _ -> :ok end)
    assert message =~ "tenant #{@tenant_id}: several apps use the same Google Play package name"
    assert message =~ "com.example.dup: app-1, app-2"
    refute message =~ "com.example.ok"
    assert {:ok, nil} = ReviewRelay.Tenants.get(@tenant_id)
    refute Tenancy.schema_exists?(@tenant_id)
  end

  test "the source key comes from the key file, --source-key or fails clearly", %{tmp_dir: tmp} do
    dir = node_data_dir!(tmp)
    File.rm!(Path.join(dir, "reviewrelay-encryption.key"))
    quiet = fn _ -> :ok end

    assert {:error, message} = SQLiteImport.run(data_dir: dir, log: quiet)
    assert message =~ "No source encryption key"
    assert {:error, message} = SQLiteImport.run(data_dir: dir, source_key: "abc", log: quiet)
    assert message =~ "not 64 hex characters"
    assert {:ok, _} = SQLiteImport.run(data_dir: dir, source_key: @node_key, log: quiet)

    assert {:error, message} = SQLiteImport.run(data_dir: Path.join(tmp, "missing"), log: quiet)
    assert message =~ "is not a directory"
  end

  test "release command bin/import-sqlite (ReviewRelay.Release.import_sqlite/2)", %{tmp_dir: tmp} do
    dir = node_data_dir!(tmp)
    parent = self()
    log = &send(parent, {:release_line, &1})

    assert :ok = ReviewRelay.Release.import_sqlite(["--data-dir", dir], started: true, log: log)
    assert_received {:release_line, "Import finished: 1 tenant(s), 10 tables, all row counts match (14 rows" <> _}

    assert {:error, "Usage: import-sqlite" <> _} = ReviewRelay.Release.import_sqlite([], started: true, log: log)
  end
end
