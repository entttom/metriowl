defmodule ReviewRelay.Auth.PoliciesTest do
  # Cross-tenant and role checks of the Accounts and auth Control resources.
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.Fixtures.Auth

  require Ash.Query
  alias ReviewRelay.Accounts.{ApiToken, AuditLog, OidcSetting, User, UserAppAccess, WebauthnCredential}
  alias ReviewRelay.Control
  alias ReviewRelay.Tenancy

  setup do
    a = TestTenants.a()
    b = TestTenants.b()
    %{a: a, b: b, admin_a: TestTenants.admin(a), admin_b: TestTenants.admin(b)}
  end

  defp forbidden?({:error, %Ash.Error.Forbidden{}}), do: true
  defp forbidden?({:ok, []}), do: true
  defp forbidden?(_), do: false

  test "a user of tenant A never reads users, audit logs or tokens of tenant B", %{a: a, b: b, admin_a: admin_a} do
    actor_a = actor(a, admin_a)
    user_fixture(b)
    ReviewRelay.Audit.log(b.id, "user.login", actor: "web:someone")

    for resource <- [User, AuditLog, ApiToken, OidcSetting, UserAppAccess] do
      assert forbidden?(Ash.read(resource, actor: actor_a, tenant: Tenancy.prefix(b.id))),
             "#{inspect(resource)} of tenant B was readable by tenant A"
    end
  end

  test "users: members read, only admins write; the security action is self-only", %{a: a, admin_a: admin_a} do
    editor = user_fixture(a, %{role: "editor"})
    other = user_fixture(a, %{role: "viewer"})
    as_editor = as(a, editor)

    assert {:ok, [_ | _]} = Ash.read(User, as_editor)

    assert {:error, %Ash.Error.Forbidden{}} =
             other |> Ash.Changeset.for_update(:update_account, %{role: "admin"}) |> Ash.update(as_editor)

    assert {:ok, _} =
             other |> Ash.Changeset.for_update(:update_account, %{display_name: "X"}) |> Ash.update(as(a, admin_a))

    assert {:error, %Ash.Error.Forbidden{}} =
             other |> Ash.Changeset.for_update(:update_security, %{totp_enabled: true}) |> Ash.update(as_editor)

    assert {:ok, _} =
             editor |> Ash.Changeset.for_update(:update_security, %{totp_enabled: false}) |> Ash.update(as_editor)

    assert {:error, %Ash.Error.Forbidden{}} =
             editor
             |> Ash.Changeset.for_update(:record_login, %{last_login_at: DateTime.utc_now()})
             |> Ash.update(as_editor)
  end

  test "audit logs are append-only through ReviewRelay.Audit", %{a: a, admin_a: admin_a} do
    assert {:error, %Ash.Error.Forbidden{}} =
             AuditLog |> Ash.Changeset.for_create(:create, %{event: "forged"}) |> Ash.create(as(a, admin_a))

    assert {:ok, entry} = ReviewRelay.Audit.log(a.id, "user.login", actor: "web:x")
    assert {:error, %Ash.Error.Forbidden{}} = Ash.destroy(entry, as(a, admin_a))
  end

  test "API tokens and OIDC settings are admin-only", %{a: a} do
    editor = user_fixture(a, %{role: "editor"})
    assert forbidden?(Ash.read(ApiToken, as(a, editor)))
    assert forbidden?(Ash.read(OidcSetting, as(a, editor)))
  end

  test "users see only their own passkeys and app access rows", %{a: a, admin_a: admin_a} do
    u1 = user_fixture(a, %{access_all_apps: false})
    u2 = user_fixture(a)
    create!(a, WebauthnCredential, %{user_id: u1.id, credential_id: "c1", public_key: "k"})
    create!(a, WebauthnCredential, %{user_id: u2.id, credential_id: "c2", public_key: "k"})
    assert {:ok, [%{credential_id: "c1"}]} = Ash.read(WebauthnCredential, as(a, u1))

    assert {:ok, [%{credential_id: "c1"}, %{credential_id: "c2"}] = _} =
             WebauthnCredential |> Ash.Query.sort(:credential_id) |> Ash.read(Tenancy.system_opts(a.id))

    app = app_fixture(a)
    create!(a, UserAppAccess, %{user_id: u1.id, app_id: app.id})
    create!(a, UserAppAccess, %{user_id: u2.id, app_id: app.id})
    assert {:ok, [%{user_id: uid}]} = Ash.read(UserAppAccess, as(a, u1))
    assert uid == u1.id
    assert {:ok, rows} = Ash.read(UserAppAccess, as(a, admin_a))
    assert length(rows) == 2
  end

  test "auth control tables are not reachable by users or server admins", %{a: a, admin_a: admin_a} do
    {server_actor, _} = server_actor(server_admin_fixture())

    for resource <- [
          Control.LoginThrottle,
          Control.IpThrottle,
          Control.RevokedSession,
          Control.AccountSessionEpoch,
          Control.SecurityStepUpWindow,
          Control.MfaTotpReplayGuard,
          Control.ServerWebauthnChallenge
        ],
        actor <- [actor(a, admin_a), server_actor] do
      assert forbidden?(Ash.read(resource, actor: actor)), "#{inspect(resource)} readable by #{actor.kind}"
    end
  end

  test "server admins read only their own account and passkeys" do
    me = server_admin_fixture()
    other = server_admin_fixture()
    {actor, _} = server_actor(me)
    assert {:ok, [%{id: id}]} = Ash.read(Control.ServerAdmin, actor: actor)
    assert id == me.id

    for admin <- [me, other] do
      Control.ServerWebauthnCredential
      |> Ash.Changeset.for_create(:create, %{server_admin_id: admin.id, credential_id: "c-#{admin.id}", public_key: "k"})
      |> Ash.create!(actor: ReviewRelay.Actor.system())
    end

    assert {:ok, [credential]} = Ash.read(Control.ServerWebauthnCredential, actor: actor)
    assert credential.server_admin_id == me.id
  end
end
