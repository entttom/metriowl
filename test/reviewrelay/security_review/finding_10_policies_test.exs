defmodule ReviewRelay.SecurityReview.Finding10PoliciesTest do
  # Security review finding 10: field policies for secret columns, admin-only audit log, app filters, own-row
  # creates, read-only control audit and no system fallback in the intelligence helpers.
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.Fixtures.Auth

  alias ReviewRelay.Accounts.{AuditLog, User}
  alias ReviewRelay.Reviews.{ResponseTemplate, ReviewNote}
  alias ReviewRelay.Settings.ServiceStatusIntegration
  alias ReviewRelay.Tenancy

  setup do
    tenant = TestTenants.a()
    %{tenant: tenant, admin: TestTenants.admin(tenant)}
  end

  test "finding 10: secret columns are hidden from members and password hashes from everyone but the system",
       %{tenant: tenant, admin: admin} do
    create!(tenant, ServiceStatusIntegration, %{
      name: "Status",
      provider: "statuspage",
      url: "https://status.example.test",
      auth_encrypted: "v2t.secret"
    })

    editor = user_fixture(tenant, %{role: "editor"})
    [row] = Ash.read!(ServiceStatusIntegration, as(tenant, editor))
    assert %Ash.ForbiddenField{} = row.auth_encrypted
    assert row.url == "https://status.example.test"

    [admin_row] = Ash.read!(ServiceStatusIntegration, as(tenant, admin))
    assert admin_row.auth_encrypted == "v2t.secret"

    user = Ash.get!(User, editor.id, as(tenant, admin))
    assert %Ash.ForbiddenField{} = user.password_hash
    assert %Ash.ForbiddenField{} = user.recovery_codes_json
    assert is_binary(Ash.get!(User, editor.id, Tenancy.system_opts(tenant.id)).password_hash)
  end

  test "finding 10: the audit log is readable by admins only", %{tenant: tenant, admin: admin} do
    ReviewRelay.Audit.log(tenant.id, "user.login", entity_type: "user", entity_id: admin.id, actor: "web:x")
    editor = user_fixture(tenant, %{role: "editor"})

    assert Ash.read!(AuditLog, as(tenant, editor)) == []
    assert [_ | _] = Ash.read!(AuditLog, as(tenant, admin))
  end

  test "finding 10: restricted users only see templates of their apps or global ones", %{tenant: tenant} do
    mine = app_fixture(tenant)
    other = app_fixture(tenant)
    viewer = user_fixture(tenant, %{role: "viewer", access_all_apps: false})
    create!(tenant, ReviewRelay.Accounts.UserAppAccess, %{user_id: viewer.id, app_id: mine.id})

    for {app_id, name} <- [{mine.id, "mine"}, {other.id, "other"}, {nil, "global"}] do
      create!(tenant, ResponseTemplate, %{app_id: app_id, name: name, kind: "text", body: "Hi"})
    end

    names = ResponseTemplate |> Ash.read!(as(tenant, viewer)) |> Enum.map(& &1.name) |> Enum.sort()
    assert names == ["global", "mine"]
  end

  test "finding 10: rows created by a user are attributed to that user only", %{tenant: tenant, admin: admin} do
    app = app_fixture(tenant)
    review = review_fixture(tenant, app)
    editor = user_fixture(tenant, %{role: "editor"})

    assert {:error, %Ash.Error.Forbidden{}} =
             ReviewNote
             |> Ash.Changeset.for_create(:create, %{review_id: review.id, user_id: admin.id, body: "spoofed"})
             |> Ash.create(as(tenant, editor))

    assert {:ok, _} =
             ReviewNote
             |> Ash.Changeset.for_create(:create, %{review_id: review.id, user_id: editor.id, body: "mine"})
             |> Ash.create(as(tenant, editor))
  end

  test "finding 10: server administrators cannot write the control audit log" do
    admin = server_admin_fixture()
    {actor, _} = server_actor(admin)
    {:ok, entry} = ReviewRelay.ControlAudit.log("tenant.created", server_admin_id: admin.id)

    assert {:error, %Ash.Error.Forbidden{}} =
             ReviewRelay.Control.ControlAuditLog
             |> Ash.Changeset.for_create(:create, %{action: "tenant.created", server_admin_id: admin.id})
             |> Ash.create(actor: actor)

    assert {:error, %Ash.Error.Forbidden{}} = Ash.destroy(entry, actor: actor)
    assert [_ | _] = Ash.read!(ReviewRelay.Control.ControlAuditLog, actor: actor)
  end

  test "finding 10: intelligence helpers never fall back to the system actor", %{tenant: tenant} do
    {server, _} = server_actor(server_admin_fixture())
    assert_raise ArgumentError, "UNSUPPORTED_ACTOR", fn -> ReviewRelay.Intelligence.Util.ash_opts(tenant.id, server) end
    assert ReviewRelay.Intelligence.Util.ash_opts(tenant.id, nil)[:actor].kind == :system
  end
end
