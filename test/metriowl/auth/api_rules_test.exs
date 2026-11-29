defmodule MetriOwl.Auth.APIRulesTest do
  @moduledoc """
  Domain rules of the Auth area that only apply to API credentials (`kind: :api_token`): no change of the own
  user's role or app access, no `manage` for tokens created through the API whoever they are for, AI connections can
  only be switched off, and revoking the calling AI connection.
  """
  use MetriOwl.DataCase, async: false

  import MetriOwl.Fixtures

  alias MetriOwl.Auth.{Access, ApiTokens, OAuth, Users}

  defp api_actor(tenant, user, scopes) do
    tenant
    |> Access.actor_for_user(user, kind: :api_token, scopes: scopes, token_id: Ash.UUID.generate())
    |> Map.put(:credential_confirmed?, true)
  end

  defp params(user, overrides) do
    Map.merge(
      %{
        "userId" => user.id,
        "displayName" => user.display_name,
        "email" => user.email,
        "role" => user.role,
        "enabled" => "true",
        "accessAllApps" => to_string(user.access_all_apps),
        "appIds" => []
      },
      overrides
    )
  end

  test "Users.update: a credential cannot change the role or app access of its own user" do
    tenant = TestTenants.a()
    admin = user_fixture(tenant, role: "admin")
    actor = api_actor(tenant, admin, ["users:manage"])

    assert {:error, error, :permission_escalation} = Users.update(actor, params(admin, %{"role" => "editor"}), nil)
    assert error == ApiTokens.escalation_error()

    assert {:error, _, :permission_escalation} =
             Users.update(actor, params(admin, %{"accessAllApps" => "false"}), nil)

    # Unchanged role and access: fine.
    assert {:ok, _} = Users.update(actor, params(admin, %{"displayName" => "New Name"}), nil)

    # Another user's role: no escalation (the step-up passes for the confirmed credential).
    other = user_fixture(tenant, role: "viewer")
    assert {:ok, _} = Users.update(actor, params(other, %{"role" => "editor"}), nil)

    # The rule does not exist for web sessions.
    web = Access.actor_for_user(tenant, admin)
    refute match?({:error, _, :permission_escalation}, Users.update(web, params(admin, %{"role" => "editor"}), nil))
  end

  test "ApiTokens.create through the API: manage is refused as confirmation_required, also for a non-admin" do
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    editor = user_fixture(tenant, role: "editor")
    actor = api_actor(tenant, admin, ["security:manage", "reviews:read"])

    for user <- [admin, editor] do
      assert {:error, error} =
               ApiTokens.create(actor, %{user_id: user.id, name: "x", scopes: ["apps:manage"], expires_at: nil})

      assert error == ApiTokens.confirmation_required_error()
    end
  end

  test "OAuth.set_enabled: API credentials may switch off, never on" do
    tenant = TestTenants.a()
    admin = TestTenants.admin(tenant)
    :ok = OAuth.set_enabled(Access.actor_for_user(tenant, admin), true, nil)

    api = api_actor(tenant, admin, ["security:manage"])
    assert {:error, error} = OAuth.set_enabled(api, true, nil)
    assert error == ApiTokens.confirmation_required_error()
    assert OAuth.enabled?(tenant.id)

    editor_api = api_actor(tenant, user_fixture(tenant, role: "editor"), ["security:manage"])
    assert {:error, _} = OAuth.set_enabled(editor_api, false, nil)
    assert OAuth.enabled?(tenant.id)

    assert :ok = OAuth.set_enabled(api, false, nil)
    refute OAuth.enabled?(tenant.id)
  end

  test "revoke_self of an AI connection that does not exist" do
    tenant = TestTenants.a()
    actor = %{api_actor(tenant, TestTenants.admin(tenant), []) | label: "oauth:" <> Ash.UUID.generate()}
    assert {:error, %MetriOwl.UserError{}} = ApiTokens.revoke_self(actor)
  end
end
