defmodule MetriOwl.Auth.PermissionsTest do
  use MetriOwl.DataCase, async: false

  require Ash.Query

  alias MetriOwl.Accounts.ApiToken
  alias MetriOwl.Actor
  alias MetriOwl.Auth.{ApiTokens, Permissions, StepUp}

  setup do
    a = TestTenants.a()
    b = TestTenants.b()
    admin = TestTenants.admin(a)
    stepped = %{actor(a, admin) | session_jti: "jti-#{System.unique_integer([:positive])}"}
    StepUp.start_window(stepped)
    %{a: a, b: b, admin: admin, admin_actor: stepped}
  end

  defp headers(token, slug \\ "tenant-a"), do: [{"authorization", "Bearer #{token}"}, {"x-metriowl-tenant", slug}]

  defp token!(actor, user, scopes, extra \\ %{}) do
    {:ok, %{token: token}} = ApiTokens.create(actor, Map.merge(%{user_id: user.id, name: "t", scopes: scopes}, extra))
    token
  end

  defp in_days(days), do: DateTime.add(DateTime.utc_now(), days * 86_400, :second)

  describe "catalog" do
    test "keeps the seven earlier scopes and no default is below the minimum role" do
      for scope <- ~w(reviews:read analytics:read incidents:read usage:read notes:write responses:write reviews:publish) do
        assert Permissions.known?(scope)
      end

      for p <- Permissions.catalog(), role <- p.defaults do
        assert Permissions.role_at_least?(role, p.min_role), "#{p.name} defaults to #{role}"
      end

      for p <- Permissions.catalog(), p.level == :manage do
        assert p.min_role == "admin" and p.defaults == []
      end

      assert Permissions.names() == Enum.uniq(Permissions.names())
      refute Permissions.get("sales:financial").defaults != []
    end

    test "every permission has an area with labels in both languages" do
      areas = Enum.map(Permissions.areas(), &elem(&1, 0))

      for p <- Permissions.catalog() do
        assert p.area in areas
        assert p.label_de != "" and p.label_en != "" and p.description_de != "" and p.description_en != ""
      end
    end
  end

  describe "support permissions" do
    @support ~w(support:read support:write support:manage)

    test "the catalog has them with minimum role, default and both languages" do
      assert Enum.all?(@support, &Permissions.known?/1)
      assert {"support", "Support", "Support"} in Permissions.areas()

      assert %{area: "support", level: :read, min_role: "viewer", defaults: ["admin", "editor", "viewer"]} =
               Permissions.get("support:read")

      assert %{area: "support", level: :write, min_role: "editor", defaults: ["admin", "editor"]} =
               Permissions.get("support:write")

      assert %{area: "support", level: :manage, min_role: "admin", defaults: []} = Permissions.get("support:manage")
      assert Permissions.manage?("support:manage")
      refute Permissions.manage?("support:write")

      for name <- @support, p = Permissions.get(name) do
        assert Permissions.label(p, "de") =~ "Support"
        assert Permissions.label(p, "en") =~ "support" or Permissions.label(p, "en") =~ "Support"
        assert Permissions.description(p, "de") != Permissions.description(p, "en")
      end

      assert Permissions.description(Permissions.get("support:read"), "de") =~ "Konversationen"
      assert Permissions.description(Permissions.get("support:read"), "en") =~ "conversations"
      assert Permissions.area_label("support", "de") == "Support"
    end

    test "the default matrix: viewers read, editors reply, only admins can be given manage", %{a: a} do
      m = Permissions.matrix(a.id)
      assert Permissions.allowed?(m, "support:read", "viewer")
      refute Permissions.allowed?(m, "support:write", "viewer")
      assert Permissions.allowed?(m, "support:write", "editor")
      assert Permissions.allowed?(m, "support:write", "admin")
      refute Permissions.allowed?(m, "support:manage", "admin")
      refute Permissions.allowed?(m, "support:manage", "editor")
      assert Permissions.disabled?(m, "support:manage")

      assert Permissions.allowed_for_role(a.id, "viewer") |> Enum.filter(&(&1 in @support)) == ["support:read"]

      assert Permissions.allowed_for_role(a.id, "editor") |> Enum.filter(&(&1 in @support)) ==
               ["support:read", "support:write"]
    end

    test "existing tokens get nothing automatically; new ones follow the role and the matrix", %{
      a: a,
      b: b,
      admin: admin,
      admin_actor: admin_actor
    } do
      viewer = user_fixture(a, %{role: "viewer"})
      editor = user_fixture(a, %{role: "editor"})
      old = token!(admin_actor, editor, ["reviews:read", "reviews:write"])
      {:ok, old_actor} = ApiTokens.authenticate(headers(old))
      refute Enum.any?(@support, &(&1 in old_actor.scopes))
      assert old_actor.denied["support:read"] == :not_granted

      assert {:error, _} = ApiTokens.create(admin_actor, %{user_id: viewer.id, name: "x", scopes: ["support:write"]})
      assert {:error, _} = ApiTokens.create(admin_actor, %{user_id: editor.id, name: "x", scopes: ["support:manage"]})

      viewer_token = token!(admin_actor, viewer, ["support:read"])
      {:ok, api} = ApiTokens.authenticate(headers(viewer_token))
      assert api.scopes == ["support:read"]

      editor_token = token!(admin_actor, editor, ["support:read", "support:write"])
      {:ok, api} = ApiTokens.authenticate(headers(editor_token))
      assert api.scopes == ["support:read", "support:write"]

      # an admin switches the permission off for editors: effective at once, per tenant
      {:ok, _} = Permissions.set_matrix(admin_actor, %{{"support:write", "editor"} => false})
      {:ok, api} = ApiTokens.authenticate(headers(editor_token))
      assert api.scopes == ["support:read"]
      assert api.denied["support:write"] == :permission_disabled
      assert Permissions.allowed?(Permissions.matrix(b.id), "support:write", "editor")

      # manage: admins only, after the matrix allows it, with a confirmed credential that expires
      {:ok, _} = Permissions.set_matrix(admin_actor, %{{"support:manage", "admin"} => true})
      manage = token!(admin_actor, admin, ["support:manage"], %{expires_at: in_days(30)})
      {:ok, api} = ApiTokens.authenticate(headers(manage))
      assert "support:manage" in api.scopes
    end
  end

  describe "matrix" do
    test "a tenant without deviations uses the default", %{a: a} do
      m = Permissions.matrix(a.id)
      assert Permissions.allowed?(m, "reviews:read", "viewer")
      assert Permissions.allowed?(m, "notes:write", "editor")
      refute Permissions.allowed?(m, "notes:write", "viewer")
      assert Permissions.allowed?(m, "reviews:publish", "admin")
      refute Permissions.allowed?(m, "users:manage", "admin")
      refute Permissions.allowed?(m, "sales:financial", "admin")
    end

    test "admins change it after step-up, audited; resetting removes the rows", %{a: a, admin_actor: admin_actor} do
      assert {:ok, [_, _]} =
               Permissions.set_matrix(admin_actor, %{
                 {"users:manage", "admin"} => true,
                 {"sales:read", "viewer"} => false
               })

      m = Permissions.matrix(a.id)
      assert Permissions.allowed?(m, "users:manage", "admin")
      refute Permissions.allowed?(m, "sales:read", "viewer")
      assert length(Ash.read!(MetriOwl.Auth.ApiPermission, MetriOwl.Tenancy.system_opts(a.id))) == 2

      [log | _] =
        MetriOwl.Accounts.AuditLog
        |> Ash.Query.filter(event == "api_permissions.updated")
        |> Ash.read!(MetriOwl.Tenancy.system_opts(a.id))

      assert log.entity_type == "api_permissions"

      assert {:ok, _} = Permissions.reset_matrix(admin_actor)
      assert Ash.read!(MetriOwl.Auth.ApiPermission, MetriOwl.Tenancy.system_opts(a.id)) == []
    end

    test "cells below the minimum role are rejected", %{a: a, admin_actor: admin_actor} do
      assert {:error, %MetriOwl.UserError{}} =
               Permissions.set_matrix(admin_actor, %{{"users:manage", "editor"} => true})

      assert {:error, %MetriOwl.UserError{}} = Permissions.set_matrix(admin_actor, %{{"nope", "admin"} => true})
      refute Permissions.allowed?(Permissions.matrix(a.id), "users:manage", "editor")
    end

    test "needs step-up and an admin web session", %{a: a, admin: admin} do
      no_window = %{actor(a, admin) | session_jti: "fresh-jti"}
      assert {:error, _} = Permissions.set_matrix(no_window, %{{"users:manage", "admin"} => true})

      editor = user_fixture(a, %{role: "editor"})
      assert {:error, _} = Permissions.set_matrix(actor(a, editor), %{{"users:manage", "admin"} => true})

      api_actor = %{actor(a, admin) | kind: :api_token, scopes: ["security:manage"], credential_confirmed?: true}
      assert {:error, _} = Permissions.set_matrix(api_actor, %{{"users:manage", "admin"} => true})
      refute Permissions.allowed?(Permissions.matrix(a.id), "users:manage", "admin")
    end

    test "tenants do not see each other's matrix", %{a: a, b: b, admin_actor: admin_actor} do
      {:ok, _} = Permissions.set_matrix(admin_actor, %{{"aso:read", "viewer"} => false})
      refute Permissions.allowed?(Permissions.matrix(a.id), "aso:read", "viewer")
      assert Permissions.allowed?(Permissions.matrix(b.id), "aso:read", "viewer")

      b_admin = TestTenants.admin(b)
      assert MetriOwl.Auth.ApiPermission |> Ash.read!(MetriOwl.Tenancy.opts(actor(b, b_admin))) == []
    end
  end

  describe "effective permissions" do
    test "a narrower matrix applies at once, a wider one does not add to existing tokens", %{
      a: a,
      admin_actor: admin_actor
    } do
      editor = user_fixture(a, %{role: "editor"})
      token = token!(admin_actor, editor, ["reviews:read", "reviews:write"])

      {:ok, actor} = ApiTokens.authenticate(headers(token))
      assert "reviews:write" in actor.scopes

      {:ok, _} = Permissions.set_matrix(admin_actor, %{{"reviews:write", "editor"} => false})
      {:ok, actor} = ApiTokens.authenticate(headers(token))
      refute "reviews:write" in actor.scopes
      assert actor.denied["reviews:write"] == :permission_disabled
      assert actor.denied["sales:read"] == :not_granted

      {:ok, _} = Permissions.set_matrix(admin_actor, %{{"reviews:write", "editor"} => true})
      {:ok, actor} = ApiTokens.authenticate(headers(token))
      assert "reviews:write" in actor.scopes
      refute "sales:read" in actor.scopes
    end

    test "a downgraded user loses role-bound permissions", %{a: a, admin_actor: admin_actor} do
      editor = user_fixture(a, %{role: "editor"})
      token = token!(admin_actor, editor, ["reviews:read", "notes:write"])

      editor |> Ash.Changeset.for_update(:update, %{role: "viewer"}) |> Ash.update!(MetriOwl.Tenancy.system_opts(a.id))

      {:ok, actor} = ApiTokens.authenticate(headers(token))
      assert actor.scopes == ["reviews:read"]
      assert actor.denied["notes:write"] == :role
      assert :error = ApiTokens.authenticate(headers(token), "notes:write")
    end

    test "financial data needs the permission and financial access", %{a: a, admin: admin, admin_actor: admin_actor} do
      {:ok, _} = Permissions.set_matrix(admin_actor, %{{"sales:financial", "viewer"} => true})
      viewer = user_fixture(a, %{role: "viewer"})
      token = token!(admin_actor, viewer, ["sales:read", "sales:financial"])

      {:ok, actor} = ApiTokens.authenticate(headers(token))
      refute Actor.financial?(actor)
      assert actor.denied["sales:financial"] == :financial_access

      {:ok, _} = Permissions.set_matrix(admin_actor, %{{"sales:financial", "admin"} => true})
      admin_token = token!(admin_actor, admin, ["sales:read", "sales:financial"])
      {:ok, admin_api} = ApiTokens.authenticate(headers(admin_token))
      assert Actor.financial?(admin_api)

      plain = token!(admin_actor, admin, ["sales:read"])
      {:ok, plain_api} = ApiTokens.authenticate(headers(plain))
      refute Actor.financial?(plain_api)
    end
  end

  describe "creating tokens" do
    test "only permissions the matrix allows for the user's role", %{a: a, admin_actor: admin_actor} do
      viewer = user_fixture(a, %{role: "viewer"})

      assert {:error, %{en: "The permission matrix does not allow these permissions for the user's role."}} =
               ApiTokens.create(admin_actor, %{user_id: viewer.id, name: "x", scopes: ["reviews:write"]})

      {:ok, _} = Permissions.set_matrix(admin_actor, %{{"aso:read", "viewer"} => false})

      assert {:error, _} = ApiTokens.create(admin_actor, %{user_id: viewer.id, name: "x", scopes: ["aso:read"]})
    end

    test "manage needs an admin user, the matrix and an expiry within 90 days", %{
      a: a,
      admin: admin,
      admin_actor: admin_actor
    } do
      editor = user_fixture(a, %{role: "editor"})

      assert {:error, %{en: "Manage permissions can only be granted to admin users."}} =
               ApiTokens.create(admin_actor, %{user_id: editor.id, name: "x", scopes: ["users:manage"]})

      assert {:error, _} =
               ApiTokens.create(admin_actor, %{
                 user_id: admin.id,
                 name: "x",
                 scopes: ["users:manage"],
                 expires_at: in_days(30)
               })

      {:ok, _} = Permissions.set_matrix(admin_actor, %{{"users:manage", "admin"} => true})

      assert {:error, %{en: "This token needs an expiry date at most 90 days ahead."}} =
               ApiTokens.create(admin_actor, %{user_id: admin.id, name: "x", scopes: ["users:manage"]})

      assert {:error, %{en: "This token needs an expiry date at most 90 days ahead."}} =
               ApiTokens.create(admin_actor, %{
                 user_id: admin.id,
                 name: "x",
                 scopes: ["users:manage"],
                 expires_at: in_days(120)
               })

      token = token!(admin_actor, admin, ["users:manage"], %{expires_at: in_days(30)})
      {:ok, api} = ApiTokens.authenticate(headers(token))
      assert "users:manage" in api.scopes and api.credential_confirmed?
    end

    test "an expired manage token is rejected", %{a: a, admin: admin, admin_actor: admin_actor} do
      {:ok, _} = Permissions.set_matrix(admin_actor, %{{"users:manage", "admin"} => true})
      token = token!(admin_actor, admin, ["users:manage", "reviews:read"], %{expires_at: in_days(1)})
      [stored] = ApiToken |> Ash.read!(MetriOwl.Tenancy.system_opts(a.id))

      stored
      |> Ash.Changeset.for_update(:update, %{expires_at: DateTime.add(DateTime.utc_now(), -60, :second)})
      |> Ash.update!(MetriOwl.Tenancy.system_opts(a.id))

      assert :error = ApiTokens.authenticate(headers(token))
    end

    test "through the API: at most the caller's permissions, never manage, always an expiry", %{
      a: a,
      admin: admin,
      admin_actor: admin_actor
    } do
      {:ok, _} = Permissions.set_matrix(admin_actor, %{{"security:manage", "admin"} => true})

      caller_token =
        token!(admin_actor, admin, ["security:manage", "reviews:read", "reviews:write"], %{expires_at: in_days(10)})

      {:ok, caller} = ApiTokens.authenticate(headers(caller_token))

      assert {:ok, %{token: created, expires_at: expires_at}} =
               ApiTokens.create(caller, %{user_id: admin.id, name: "child", scopes: ["reviews:read"]})

      assert DateTime.diff(expires_at, DateTime.utc_now(), :day) in 89..90
      {:ok, child} = ApiTokens.authenticate(headers(created))
      assert child.scopes == ["reviews:read"]
      refute child.credential_confirmed?

      assert {:error, %{en: "A credential cannot grant permissions it does not have itself."}} =
               ApiTokens.create(caller, %{user_id: admin.id, name: "x", scopes: ["sales:read"]})

      assert {:error, %{en: "This needs a confirmation with password or 2FA in the web interface."}} =
               ApiTokens.create(caller, %{user_id: admin.id, name: "x", scopes: ["security:manage"]})

      assert Enum.any?(Ash.read!(ApiToken, MetriOwl.Tenancy.system_opts(a.id)), &(&1.created_via == "api"))
    end

    test "a token revokes itself", %{admin: admin, admin_actor: admin_actor} do
      token = token!(admin_actor, admin, ["reviews:read"])
      {:ok, api} = ApiTokens.authenticate(headers(token))
      assert :ok = ApiTokens.revoke_self(api)
      assert :error = ApiTokens.authenticate(headers(token))
    end
  end

  describe "step-up for API credentials" do
    test "a confirmed credential with manage passes, others do not", %{a: a, admin: admin, admin_actor: admin_actor} do
      {:ok, _} = Permissions.set_matrix(admin_actor, %{{"users:manage", "admin"} => true})
      confirmed = token!(admin_actor, admin, ["users:manage"], %{expires_at: in_days(5)})
      {:ok, api} = ApiTokens.authenticate(headers(confirmed))
      assert :ok = StepUp.verify(api, %{})

      plain = token!(admin_actor, admin, ["reviews:read"], %{expires_at: in_days(5)})
      {:ok, plain_api} = ApiTokens.authenticate(headers(plain))
      assert {:error, _} = StepUp.verify(plain_api, %{})

      {:ok, _} = Permissions.set_matrix(admin_actor, %{{"security:manage", "admin"} => true})
      caller = token!(admin_actor, admin, ["security:manage", "reviews:read"], %{expires_at: in_days(5)})
      {:ok, caller_api} = ApiTokens.authenticate(headers(caller))
      {:ok, %{token: child}} = ApiTokens.create(caller_api, %{user_id: admin.id, name: "c", scopes: ["reviews:read"]})
      {:ok, child_api} = ApiTokens.authenticate(headers(child))
      assert {:error, _} = StepUp.verify(child_api, %{})

      assert MetriOwl.Accounts.AuditLog
             |> Ash.Query.filter(event == "security.step_up_credential")
             |> Ash.read!(MetriOwl.Tenancy.system_opts(a.id))
             |> length() == 1
    end
  end
end
