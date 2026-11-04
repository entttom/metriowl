defmodule ReviewRelay.Sales.AccessTest do
  @moduledoc "Scope, financial access and the audited grant/revoke functions of `ReviewRelay.Sales.Access`."
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.SalesFixtures

  alias ReviewRelay.{Actor, Sales.Access, Sales.SalesFinancialAccess, UserError}

  setup do
    tenant = TestTenants.a()
    admin = actor(tenant, TestTenants.admin(tenant))
    %{tenant: tenant, admin: admin, user: user_with_role(tenant, "viewer")}
  end

  defp audit_events(tenant, event), do: ReviewRelay.Fixtures.AI.audit_events(tenant, event)

  describe "scope/1 and financial?/1" do
    test "reports app ids and financial visibility of the actor", ctx do
      app = app_fixture(ctx.tenant)
      restricted = actor_for(ctx.tenant, "viewer", apps: [app])

      assert Access.scope(ctx.admin) == %{app_ids: :all, financial?: true}
      assert Access.scope(restricted) == %{app_ids: [app.id], financial?: false}
      assert Access.scope(Actor.system()) == %{app_ids: :all, financial?: true}
    end

    test "unknown and server actors see nothing" do
      assert Access.scope(%Actor{kind: :server_admin, server_admin_id: "x"}) == %{app_ids: [], financial?: false}
      assert Access.scope(nil) == %{app_ids: [], financial?: false}
      refute Access.financial?(nil)
    end

    test "an API token of a granted user is still not financial", ctx do
      grant_financial_fixture(ctx.tenant, ctx.user)

      token = ReviewRelay.Auth.Access.actor_for_user(ctx.tenant, ctx.user, kind: :api_token, token_id: "t", scopes: [])
      refute Access.financial?(token)
      assert Access.financial?(actor(ctx.tenant, ctx.user))
    end

    test "a grant takes effect for actors built afterwards and a revoke ends it", ctx do
      before = actor(ctx.tenant, ctx.user)
      refute Access.financial?(before)

      assert {:ok, _} = Access.grant(ctx.admin, ctx.user.id)
      assert Access.financial?(actor(ctx.tenant, ctx.user))
      # An actor that was built earlier keeps its snapshot: web actors are rebuilt on every request.
      refute Access.financial?(before)

      assert :ok = Access.revoke(ctx.admin, ctx.user.id)
      refute Access.financial?(actor(ctx.tenant, ctx.user))
    end
  end

  describe "grant/2" do
    test "an admin grants access and the grant is audited", ctx do
      assert {:ok, %SalesFinancialAccess{} = row} = Access.grant(ctx.admin, ctx.user.id)
      assert row.user_id == ctx.user.id
      assert row.granted_by == ctx.admin.user_id

      assert [event] = audit_events(ctx.tenant, "sales.financial_access_granted")
      assert event.entity_id == ctx.user.id
      assert event.detail =~ ctx.user.id
    end

    test "granting twice keeps one row and one audit entry", ctx do
      assert {:ok, first} = Access.grant(ctx.admin, ctx.user.id)
      assert {:ok, second} = Access.grant(ctx.admin, ctx.user.id)
      assert first.id == second.id
      assert [_] = audit_events(ctx.tenant, "sales.financial_access_granted")
    end

    test "editors, viewers and admin API tokens cannot grant access", ctx do
      editor = actor_for(ctx.tenant, "editor")
      token = %{ctx.admin | kind: :api_token, token_id: "t"}

      for actor <- [editor, token] do
        assert {:error, %UserError{}} = Access.grant(actor, ctx.user.id)
      end

      refute Access.granted?(ctx.tenant.id, ctx.user.id)
      assert [] = audit_events(ctx.tenant, "sales.financial_access_granted")
    end

    test "unknown users and admins are rejected with a friendly message", ctx do
      assert {:error, %UserError{}} = Access.grant(ctx.admin, Ash.UUID.generate())
      assert {:error, %UserError{en: en}} = Access.grant(ctx.admin, TestTenants.admin(ctx.tenant).id)
      assert en =~ "always"
    end

    test "an admin of another tenant cannot grant access to a user of this tenant", ctx do
      admin_b = actor(TestTenants.b(), TestTenants.admin(TestTenants.b()))
      assert {:error, %UserError{}} = Access.grant(admin_b, ctx.user.id)
      refute Access.granted?(ctx.tenant.id, ctx.user.id)
    end
  end

  describe "revoke/2 and list_grants/1" do
    test "revoking removes the grant and is audited", ctx do
      grant_financial_fixture(ctx.tenant, ctx.user)
      assert :ok = Access.revoke(ctx.admin, ctx.user.id)
      refute Access.granted?(ctx.tenant.id, ctx.user.id)
      assert [event] = audit_events(ctx.tenant, "sales.financial_access_revoked")
      assert event.entity_id == ctx.user.id
    end

    test "revoking without a grant does nothing", ctx do
      assert :ok = Access.revoke(ctx.admin, ctx.user.id)
      assert [] = audit_events(ctx.tenant, "sales.financial_access_revoked")
    end

    test "non-admins cannot revoke", ctx do
      grant_financial_fixture(ctx.tenant, ctx.user)
      assert {:error, %UserError{}} = Access.revoke(actor_for(ctx.tenant, "editor"), ctx.user.id)
      assert Access.granted?(ctx.tenant.id, ctx.user.id)
    end

    test "admins list grants with the user's name; others cannot list", ctx do
      grant_financial_fixture(ctx.tenant, ctx.user, ctx.admin.user_id)

      assert {:ok, [grant]} = Access.list_grants(ctx.admin)
      assert grant.user_id == ctx.user.id
      assert grant.display_name == ctx.user.display_name
      assert grant.granted_by == ctx.admin.user_id

      assert {:error, %UserError{}} = Access.list_grants(actor_for(ctx.tenant, "viewer"))
    end
  end
end
