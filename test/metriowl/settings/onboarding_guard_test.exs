defmodule MetriOwl.Settings.OnboardingGuardTest do
  @moduledoc """
  The tenant-wide setup decisions (`MetriOwl.Onboarding.skip_step/3`, `resume_step/3`, `dismiss/2`, `restore/2`)
  are admin-only in the domain, not only through the admin live session: an editor, an admin of another tenant and
  a non-admin API credential are refused; an admin API credential may.
  """
  use MetriOwl.DataCase, async: false

  import MetriOwl.Fixtures

  alias MetriOwl.Auth.Access
  alias MetriOwl.Onboarding

  test "only admins of the tenant decide" do
    a = TestTenants.a()
    b = TestTenants.b()
    editor = actor(a, user_fixture(a, role: "editor"))
    other_admin = actor(b, TestTenants.admin(b))
    editor_api = Access.actor_for_user(a, user_fixture(a, role: "editor"), kind: :api_token, scopes: [])

    for actor <- [editor, other_admin, editor_api] do
      assert {:error, :forbidden} = Onboarding.skip_step(a.id, actor, "ai")
      assert {:error, :forbidden} = Onboarding.resume_step(a.id, actor, "ai")
      assert {:error, :forbidden} = Onboarding.dismiss(a.id, actor)
      assert {:error, :forbidden} = Onboarding.restore(a.id, actor)
    end

    refute Onboarding.tenant_flags(a.id).dismissed
    assert Onboarding.tenant_flags(a.id).skipped == MapSet.new()

    admin_api =
      Access.actor_for_user(a, TestTenants.admin(a), kind: :api_token, scopes: ["settings:manage"])

    assert :ok = Onboarding.skip_step(a.id, admin_api, "ai")
    assert :ok = Onboarding.dismiss(a.id, admin_api)
    assert %{dismissed: true} = Onboarding.tenant_flags(a.id)
  end
end
