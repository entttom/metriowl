defmodule ReviewRelay.TenancyTest do
  # Port of the isolation checks in src/scripts/tenancy-test.ts.
  use ReviewRelay.DataCase, async: false

  alias ReviewRelay.Reviews.App

  test "every tenant has its own schema with all tables" do
    a = TestTenants.a()
    b = TestTenants.b()
    assert ReviewRelay.Tenancy.schema_exists?(a.id)
    assert ReviewRelay.Tenancy.schema_exists?(b.id)

    %{rows: [[count]]} =
      ReviewRelay.Repo.query!("SELECT count(*) FROM information_schema.tables WHERE table_schema = $1", [
        ReviewRelay.Tenancy.prefix(a.id)
      ])

    assert count >= 114
  end

  test "a query without tenant fails instead of reading globally" do
    assert_raise Ash.Error.Invalid, fn -> Ash.read!(App, actor: ReviewRelay.Actor.system()) end
  end

  test "a user of tenant A never sees data of tenant B" do
    a = TestTenants.a()
    b = TestTenants.b()
    app_b = app_fixture(b, %{name: "Secret B"})
    admin_a = TestTenants.admin(a)
    actor_a = actor(a, admin_a)

    assert [] = Ash.read!(App, ReviewRelay.Tenancy.opts(actor_a))

    # Passing tenant B's schema with tenant A's actor is forbidden by policy.
    assert no_rows?(Ash.read(App, actor: actor_a, tenant: ReviewRelay.Tenancy.prefix(b.id)))

    assert {:error, _} = Ash.get(App, app_b.id, ReviewRelay.Tenancy.opts(actor_a))
  end

  test "server administrators never reach tenant data" do
    b = TestTenants.b()
    _app = app_fixture(b)
    server_actor = %ReviewRelay.Actor{kind: :server_admin, server_admin_id: Ash.UUID.generate()}
    assert no_rows?(Ash.read(App, actor: server_actor, tenant: ReviewRelay.Tenancy.prefix(b.id)))
  end

  test "login emails are unique across tenants and stored only as digest" do
    a = TestTenants.a()
    b = TestTenants.b()
    _ = user_fixture(a, %{email: "shared@example.test"})
    assert {:error, :login_email_already_exists} = ReviewRelay.LoginDirectory.ensure_available("Shared@Example.test ")
    assert [%{tenant_id: tid}] = ReviewRelay.LoginDirectory.candidates("shared@example.test")
    assert tid == a.id
    _ = b

    %{rows: rows} = ReviewRelay.Repo.query!("SELECT email_digest FROM login_directory")
    refute Enum.any?(rows, fn [digest] -> String.contains?(digest, "@") end)
  end

  # Forbidden reads are filtered to nothing (or rejected) – either way no row of the other tenant comes back.
  defp no_rows?({:ok, []}), do: true
  defp no_rows?({:error, %Ash.Error.Forbidden{}}), do: true
  defp no_rows?(_), do: false

  test "tenant ids are validated before they become schema names" do
    assert_raise ArgumentError, fn -> ReviewRelay.Tenancy.prefix("public; DROP SCHEMA x") end

    assert ReviewRelay.Tenancy.prefix("639E65CD-3462-4f74-b0f3-8fdd78c6b614") ==
             "tenant_639e65cd_3462_4f74_b0f3_8fdd78c6b614"
  end

  test "a new tenant only becomes enabled after its schema and first admin exist" do
    parent = self()

    :telemetry.attach(
      "tenant-create-probe",
      [:review_relay, :repo, :query],
      fn _event, _measurements, %{query: query}, _ ->
        if String.contains?(query, "CREATE SCHEMA") do
          enabled = ReviewRelay.Repo.query!("SELECT enabled FROM tenants WHERE slug = 'race-probe'").rows
          send(parent, {:enabled_while_provisioning, enabled})
        end
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach("tenant-create-probe") end)

    {:ok, %{tenant: tenant}} =
      ReviewRelay.Tenants.create(%{
        name: "Race probe",
        slug: "race-probe",
        admin_email: "race@probe.test",
        admin_password: "race-probe-password",
        admin_password_confirm: "race-probe-password"
      })

    assert_received {:enabled_while_provisioning, [[false]]}
    assert tenant.enabled
    ReviewRelay.Tenancy.drop_schema!(tenant.id)
  end
end
