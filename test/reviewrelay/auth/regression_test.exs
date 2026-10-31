defmodule ReviewRelay.Auth.RegressionTest do
  # Port of the session, MFA, step-up and revocation cases of src/scripts/review-regression-test.ts.
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.Fixtures.Auth

  alias ReviewRelay.Auth.{LoginThrottle, PasswordChange, Passwords, Session, StepUp, TOTP}
  alias ReviewRelay.Control.{RevokedSession, SecurityStepUpWindow}

  @system [actor: ReviewRelay.Actor.system()]

  setup do
    tenant = TestTenants.a()
    %{tenant: tenant}
  end

  test "regression: beginning MFA keeps the session version; confirming it rotates it; active MFA cannot be restarted",
       %{tenant: tenant} do
    user = user_fixture(tenant, %{role: "admin"})
    before = Session.new_tenant_session(tenant.id, user.id)
    {:ok, %{secret: secret}} = TOTP.begin({:tenant, tenant.id, user.id})
    during = Session.new_tenant_session(tenant.id, user.id)
    assert during["ver"] == before["ver"], "Beginning MFA enrollment invalidated the session before confirmation"
    assert {:ok, _} = Session.verify(before)

    assert TOTP.confirm({:tenant, tenant.id, user.id}, totp_code(secret))
    after_change = Session.new_tenant_session(tenant.id, user.id)
    refute after_change["ver"] == before["ver"]
    assert :error = Session.verify(before)
    assert {:error, :already_enabled} = TOTP.begin({:tenant, tenant.id, user.id})
  end

  test "regression: parallel step-up attempts cannot pass the throttle", %{tenant: tenant} do
    user = user_fixture(tenant, %{password_hash: Passwords.hash("correct-horse-battery")})

    results =
      1..14
      |> Enum.map(fn i ->
        Task.async(fn -> StepUp.verify_tenant(tenant.id, user.id, %{password: "wrong-#{i}"}) end)
      end)
      |> Enum.map(&Task.await(&1, 30_000))

    assert Enum.all?(results, &(&1 == {:error, :reauth_required})), "Wrong step-up password was accepted"

    failures =
      ReviewRelay.Control.LoginThrottle |> Ash.read!(@system) |> Enum.map(& &1.failures) |> Enum.max(fn -> 0 end)

    assert failures <= 10, "Parallel step-up attempts passed the throttle: #{failures} failures recorded"

    assert {:error, :reauth_required} =
             StepUp.verify_tenant(tenant.id, user.id, %{password: "correct-horse-battery"}),
           "Security step-up allowed unlimited password guesses"
  end

  test "regression: self-service password change rules, session invalidation and throttle", %{tenant: tenant} do
    user = user_fixture(tenant, %{password_hash: Passwords.hash("old-password-123")})
    old_session = Session.new_tenant_session(tenant.id, user.id)
    change = &PasswordChange.change_tenant(tenant.id, user.id, &1)

    input = fn current, new, confirm -> %{current_password: current, new_password: new, confirm_password: confirm} end
    assert {:error, :too_short} = change.(input.("old-password-123", "short", "short"))
    assert {:error, :mismatch} = change.(input.("old-password-123", "new-password-456", "new-password-457"))
    assert {:error, :unchanged} = change.(input.("old-password-123", "old-password-123", "old-password-123"))
    assert {:error, :current_invalid} = change.(input.("wrong-password-1", "new-password-456", "new-password-456"))
    assert Passwords.verify("old-password-123", reload_user(tenant, user).password_hash)

    assert :ok = change.(input.("old-password-123", "new-password-456", "new-password-456"))
    assert Passwords.verify("new-password-456", reload_user(tenant, user).password_hash)
    refute Passwords.verify("old-password-123", reload_user(tenant, user).password_hash)
    new_session = Session.new_tenant_session(tenant.id, user.id)
    refute old_session["ver"] == new_session["ver"]
    assert :error = Session.verify(old_session)

    for i <- 1..10, do: change.(input.("wrong-guess-#{i}", "third-password-789", "third-password-789"))
    assert {:error, _} = change.(input.("new-password-456", "third-password-789", "third-password-789"))
    assert Passwords.verify("new-password-456", reload_user(tenant, user).password_hash)
  end

  describe "regression: server-side session revocation" do
    test "sessions carry jti/iat; malformed sessions are rejected", %{tenant: tenant} do
      user = user_fixture(tenant)
      session = Session.new_tenant_session(tenant.id, user.id)
      assert is_binary(session["jti"]) and is_integer(session["iat"])
      assert {:ok, _} = Session.verify(%{session | "jti" => "hand-made"})

      for {label, broken} <- [
            {"no jti/iat", Map.drop(session, ["jti", "iat"])},
            {"no jti", Map.delete(session, "jti")},
            {"no iat", Map.delete(session, "iat")},
            {"empty jti", Map.put(session, "jti", "")}
          ] do
        assert Session.verify(broken) == :error, "Session with #{label} was accepted"
      end
    end

    test "logout revokes exactly that session; sign-out-everywhere rejects older sessions of that account only",
         %{tenant: tenant} do
      user = user_fixture(tenant)
      other_user = user_fixture(tenant)
      a = Session.new_tenant_session(tenant.id, user.id)
      b = Session.new_tenant_session(tenant.id, user.id)
      other = Session.new_tenant_session(tenant.id, other_user.id)

      Session.revoke(a)
      assert :error = Session.verify(a), "Logged-out session is still accepted"
      assert {:ok, _} = Session.verify(b), "Logout revoked another session of the same account"

      Process.sleep(5)
      Session.bump_epoch(Session.account_key(b))
      assert :error = Session.verify(b), "Sign-out-everywhere left an earlier session valid"
      Process.sleep(2)
      assert {:ok, _} = Session.verify(Session.new_tenant_session(tenant.id, user.id))
      assert {:ok, _} = Session.verify(other), "Sign-out-everywhere affected another account"

      rows = Ash.read!(RevokedSession, @system)
      assert length(rows) == 1
      refute Enum.any?(rows, &(&1.jti_hash == a["jti"])), "Revocation list must store only hashed ids"
    end
  end

  describe "regression: sudo mode (step-up window)" do
    test "rules: which changes need a step-up" do
      target = %{role: "editor", email: "person@example.com", enabled: true}
      same = %{role: "editor", email: "person@example.com", enabled: true, new_password: ""}
      assert StepUp.user_update_needs_step_up?(target, %{same | role: "admin"})
      assert StepUp.user_update_needs_step_up?(target, %{same | new_password: "new-password-123"})
      assert StepUp.user_update_needs_step_up?(target, %{same | email: "attacker@example.com"})

      assert StepUp.user_update_needs_step_up?(%{target | role: "admin", enabled: false}, %{
               same
               | role: "admin",
                 enabled: true
             })

      refute StepUp.user_update_needs_step_up?(target, same)
      refute StepUp.user_update_needs_step_up?(target, %{same | enabled: false})
      assert StepUp.user_create_needs_step_up?("admin")
      refute StepUp.user_create_needs_step_up?("editor")
      assert "api_token_create" in StepUp.platform_actions()
      assert "oidc_save" in StepUp.platform_actions()
      assert "backup_save" in StepUp.operations_actions()
    end

    test "inline confirmation opens a window for exactly this session; expired windows end", %{tenant: tenant} do
      admin = user_fixture(tenant, %{role: "admin", password_hash: Passwords.hash("sudo-password-123")})
      other = user_fixture(tenant, %{role: "admin"})
      {session, _} = session_actor(tenant, admin)
      {other_session, _} = session_actor(tenant, admin)
      {foreign, _} = session_actor(tenant, other)

      rejects = fn result ->
        assert {:error, %ReviewRelay.UserError{de: de, en: en}} = result
        assert de != "" and en != ""
      end

      rejects.(StepUp.verify(session, %{}, nil))
      rejects.(StepUp.verify(session, %{"stepUpPassword" => "wrong-password"}, nil))
      rejects.(StepUp.verify(nil, %{"stepUpPassword" => "sudo-password-123"}, nil))
      rejects.(StepUp.verify(foreign, %{"stepUpPassword" => "sudo-password-123"}, nil))
      refute StepUp.active?(session), "Failed step-up opened the sudo window"

      assert :ok = StepUp.verify(session, %{"stepUpPassword" => "sudo-password-123"}, nil)
      assert StepUp.active?(session), "Inline step-up did not open the sudo window"
      assert :ok = StepUp.verify(session, %{}, nil)
      refute StepUp.active?(other_session), "Sudo window leaked to another session of the same account"
      rejects.(StepUp.verify(other_session, %{}, nil))

      SecurityStepUpWindow
      |> Ash.read!(@system)
      |> Enum.each(fn row ->
        row
        |> Ash.Changeset.for_update(:update, %{elevated_until: DateTime.add(DateTime.utc_now(), -1, :second)})
        |> Ash.update!(@system)
      end)

      refute StepUp.active?(session), "Expired sudo window is still active"
      rejects.(StepUp.verify(session, %{}, nil))
    end

    test "a 2FA code confirms as well and shares the replay guard", %{tenant: tenant} do
      admin = user_fixture(tenant, %{role: "admin"})
      {secret, _codes} = enable_totp!({:tenant, tenant.id, admin.id})
      {session, _} = session_actor(tenant, admin)
      code = totp_code(secret)
      assert :ok = StepUp.verify(session, %{"stepUpCode" => code}, nil)
      StepUp.end_window(session)
      assert {:error, _} = StepUp.verify(session, %{"stepUpCode" => code}, nil), "TOTP code was accepted twice"
    end
  end

  test "throttle scopes keep tenant step-up separate from the login directory", %{tenant: tenant} do
    user = user_fixture(tenant)
    for _ <- 1..10, do: StepUp.verify_tenant(tenant.id, user.id, %{password: "wrong-password!"})
    assert LoginThrottle.status("tenant:#{tenant.id}", user.id).blocked
    refute LoginThrottle.status("tenant-directory", user.email).blocked
  end
end
