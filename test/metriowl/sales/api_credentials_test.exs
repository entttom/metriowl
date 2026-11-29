defmodule MetriOwl.Sales.APICredentialsTest do
  @moduledoc """
  The rules the sales domain applies to API credentials (`kind: :api_token`) since the REST/MCP operations exist:
  financial access grants and source management need an admin's credential with the effective `sales:manage`, grants,
  revokes, disconnect and purge also a step-up confirmed credential; explanations need an editor; dashboards, the
  overview and the own currency belong to the credential's user.
  """
  use MetriOwl.DataCase, async: false

  alias MetriOwl.Sales.{Access, AISummary, Dashboards, HomeViews, Preferences, Sources}
  alias MetriOwl.{SalesFixtures, TestTenants, UserError}

  setup do
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    editor = SalesFixtures.user_with_role(tenant, "editor")
    %{tenant: tenant, admin: admin, editor: editor}
  end

  defp credential(tenant, user, scopes, confirmed? \\ true) do
    actor = MetriOwl.Auth.Access.actor_for_user(tenant, user, kind: :api_token, scopes: scopes, token_id: "tok-1")
    %{actor | credential_confirmed?: confirmed?}
  end

  describe "financial access grants" do
    test "an admin credential with sales:manage that is confirmed grants and revokes", ctx do
      actor = credential(ctx.tenant, ctx.admin, ["sales:manage"])

      assert {:ok, _} = Access.grant(actor, ctx.editor.id)
      assert Access.granted?(ctx.tenant.id, ctx.editor.id)
      assert {:ok, [%{user_id: user_id}]} = Access.list_grants(actor)
      assert user_id == ctx.editor.id
      assert :ok = Access.revoke(actor, ctx.editor.id)
      refute Access.granted?(ctx.tenant.id, ctx.editor.id)
    end

    test "without sales:manage, without confirmation or as an editor nothing is granted", ctx do
      for actor <- [
            credential(ctx.tenant, ctx.admin, ["sales:read"]),
            credential(ctx.tenant, ctx.admin, ["sales:manage"], false),
            credential(ctx.tenant, ctx.editor, ["sales:manage"])
          ] do
        assert {:error, %UserError{}} = Access.grant(actor, ctx.editor.id)
      end

      assert {:error, %UserError{}} = Access.list_grants(credential(ctx.tenant, ctx.admin, ["sales:read"]))
      refute Access.granted?(ctx.tenant.id, ctx.editor.id)
    end
  end

  describe "sources" do
    test "an admin credential with sales:manage manages sources; disconnect and purge need confirmation", ctx do
      source = SalesFixtures.source_fixture(ctx.tenant)
      unconfirmed = credential(ctx.tenant, ctx.admin, ["sales:manage"], false)

      assert [_] = Sources.list(unconfirmed)
      assert {:error, %UserError{}} = Sources.disconnect(unconfirmed, source.id)
      assert {:error, %UserError{}} = Sources.purge(unconfirmed, source.id)

      assert [] = Sources.list(credential(ctx.tenant, ctx.admin, ["sales:read"]))
      assert [] = Sources.list(credential(ctx.tenant, ctx.editor, ["sales:manage"]))

      confirmed = credential(ctx.tenant, ctx.admin, ["sales:manage"])
      assert :ok = Sources.disconnect(confirmed, source.id)
      assert :ok = Sources.purge(confirmed, source.id)
      assert [] = Sources.list(confirmed)
    end
  end

  describe "explanations" do
    test "viewers (web and credential) are refused before anything is loaded", ctx do
      app = app_fixture(ctx.tenant)
      insight = SalesFixtures.insight_fixture(ctx.tenant, app, %{ai_summary: "Stored"})
      viewer = SalesFixtures.user_with_role(ctx.tenant, "viewer")

      for actor <- [MetriOwl.Auth.Access.actor_for_user(ctx.tenant, viewer), credential(ctx.tenant, viewer, [])] do
        assert {:error, %UserError{en: en}} = AISummary.explain(actor, {:insight, insight.id})
        assert en =~ "Only editors and admins"
      end

      assert {:ok, "Stored"} = AISummary.explain(credential(ctx.tenant, ctx.editor, []), {:insight, insight.id})
    end
  end

  describe "dashboards, overview and currency of the credential's user" do
    test "are created for and stored with the user", ctx do
      actor = credential(ctx.tenant, ctx.editor, ["dashboards:write"])
      web = MetriOwl.Auth.Access.actor_for_user(ctx.tenant, ctx.editor)

      assert [first] = Dashboards.ensure(actor, "en")
      assert first.user_id == ctx.editor.id
      assert {:ok, created} = Dashboards.create(actor, "Mine")
      assert Enum.map(Dashboards.list(web), & &1.id) |> Enum.sort() == Enum.sort([first.id, created.id])

      view = HomeViews.ensure(actor, "en")
      assert view.user_id == ctx.editor.id
      assert HomeViews.ensure(web, "de").id == view.id

      assert {:ok, "USD"} = Preferences.set_personal_currency(actor, "USD")
      assert Preferences.personal_currency(web) == "USD"

      # a team template still needs an admin
      assert {:error, %UserError{}} = Dashboards.publish_template(actor, created.id, "Team")
    end
  end
end
