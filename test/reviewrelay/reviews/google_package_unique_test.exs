defmodule ReviewRelay.Reviews.GooglePackageUniqueTest do
  @moduledoc """
  One Google Play package name per tenant: `AppSettings.save_google_app/2` checks it (case-insensitive) under the
  `android-app:<tenant>` lock, the unique index `apps_google_package_name_unique` backs it up, and the tenant
  migration leaves a schema with existing duplicates unchanged instead of failing or deleting data.
  """
  use ReviewRelay.DataCase, async: false

  import ExUnit.CaptureLog
  import ReviewRelay.ReviewsFixtures

  alias ReviewRelay.{Repo, Tenancy}
  alias ReviewRelay.Reviews.{App, AppSettings}

  @migration ReviewRelay.Repo.TenantMigrations.GooglePackageNameUnique
  @version 20_261_111_150_755

  setup do
    tenant = TestTenants.a()
    {:ok, tenant: tenant, actor: actor(tenant, TestTenants.admin(tenant)), gp: google_connection_fixture(tenant)}
  end

  defp save(actor, app, gp, package) do
    AppSettings.save_google_app(actor, %{
      "appId" => app.id,
      "googleConnectionId" => gp.id,
      "packageName" => package,
      "enabled" => "1"
    })
  end

  defp create_app(tenant, attrs) do
    App
    |> Ash.Changeset.for_create(:create, Map.merge(%{name: "App #{System.unique_integer([:positive])}"}, attrs))
    |> Ash.create(sys(tenant))
  end

  describe "AppSettings.save_google_app/2" do
    test "rejects a package name another app uses (case-insensitive); the own app may keep it", %{
      tenant: tenant,
      actor: actor,
      gp: gp
    } do
      owner = app_fixture(tenant, %{name: "Owner"})
      other = app_fixture(tenant, %{name: "Other"})

      assert {:ok, _} = save(actor, owner, gp, "com.example.shared")
      assert {:ok, _} = save(actor, owner, gp, "com.example.shared")

      assert {:error, {de, en}, nil} = save(actor, other, gp, "COM.Example.Shared")
      assert de =~ "bereits der App „Owner“ zugeordnet"
      assert en =~ "already assigned to the app “Owner”"
      assert is_nil(reload(tenant, other).google_package_name)
      refute audit_exists?(tenant, "app.google_play_updated", other.id)
    end

    test "a package name of another tenant does not block", %{tenant: tenant, actor: actor, gp: gp} do
      b = TestTenants.b()
      app_fixture(b, %{google_package_name: "com.example.both"})
      app = app_fixture(tenant)

      assert {:ok, _} = save(actor, app, gp, "com.example.both")
      assert reload(tenant, app).google_package_name == "com.example.both"
    end

    test "a connection deleted meanwhile is reported, nothing is written", %{tenant: tenant, actor: actor} do
      app = app_fixture(tenant)
      gone = google_connection_fixture(tenant)
      Ash.destroy!(gone, sys(tenant))

      assert {:error, {"Die ausgewählte Google-Play-Verbindung existiert nicht mehr.", _}, nil} =
               save(actor, app, gone, "com.example.gone")

      assert is_nil(reload(tenant, app).google_package_name)
    end
  end

  describe "unique index apps_google_package_name_unique" do
    test "exists in the tenant schema: lower(google_package_name), only for real package names", %{tenant: tenant} do
      %{rows: [[definition]]} =
        Repo.query!("SELECT indexdef FROM pg_indexes WHERE schemaname = $1 AND indexname = $2", [
          Tenancy.prefix(tenant.id),
          "apps_google_package_name_unique"
        ])

      assert definition =~ "CREATE UNIQUE INDEX"
      assert definition =~ "lower(google_package_name)"
      assert definition =~ "IS NOT NULL"
      assert definition =~ "<> ''"
    end

    test "rejects a second app with the same package name in another case; NULL and '' repeat freely", %{
      tenant: tenant
    } do
      assert {:ok, _} = create_app(tenant, %{google_package_name: "com.example.idx"})

      assert {:error, %Ash.Error.Invalid{errors: errors}} =
               create_app(tenant, %{google_package_name: "COM.example.IDX"})

      assert Enum.any?(errors, &match?(%{field: :google_package_name}, &1))

      for value <- ["", "", nil, nil], do: assert({:ok, _} = create_app(tenant, %{google_package_name: value}))

      # Other tenants have their own index.
      assert {:ok, _} = create_app(TestTenants.b(), %{google_package_name: "com.example.idx"})
    end
  end

  describe "tenant migration" do
    defp scratch_schema!(name, packages) do
      Repo.query!(~s[CREATE SCHEMA "#{name}"])
      Repo.query!(~s[CREATE TABLE "#{name}".apps (id text PRIMARY KEY, google_package_name text)])

      for {package, i} <- Enum.with_index(packages),
          do: Repo.query!(~s[INSERT INTO "#{name}".apps (id, google_package_name) VALUES ($1, $2)], ["a#{i}", package])

      name
    end

    defp index?(schema) do
      %{rows: rows} =
        Repo.query!(
          "SELECT 1 FROM pg_indexes WHERE schemaname = $1 AND indexname = 'apps_google_package_name_unique'",
          [
            schema
          ]
        )

      rows != []
    end

    defp migrate(schema) do
      with_log(fn ->
        Ecto.Migrator.up(Repo, @version, @migration, prefix: schema, log: false, migration_lock: false)
      end)
    end

    test "creates the index where the data allows it ('' and NULL repeat)" do
      schema = scratch_schema!("tenant_gpunique_clean", ["com.example.a", "com.example.b", "", "", nil, nil])

      assert {:ok, _log} = migrate(schema)
      assert index?(schema)
    end

    test "leaves a schema with duplicate package names unchanged and says so" do
      schema = scratch_schema!("tenant_gpunique_dupes", ["com.example.dup", "COM.Example.Dup", "com.example.ok"])

      assert {:ok, log} = migrate(schema)
      assert log =~ "tenant_gpunique_dupes.apps has 1 duplicate Google Play package name(s)"
      refute index?(schema)

      # No row was deleted or changed.
      %{rows: rows} = Repo.query!(~s[SELECT google_package_name FROM "#{schema}".apps ORDER BY id])
      assert rows == [["com.example.dup"], ["COM.Example.Dup"], ["com.example.ok"]]
    end
  end
end
