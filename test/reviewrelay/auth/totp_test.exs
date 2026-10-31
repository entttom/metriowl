defmodule ReviewRelay.Auth.TOTPTest do
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.Fixtures.Auth

  alias ReviewRelay.Auth.TOTP

  setup do
    tenant = TestTenants.a()
    user = user_fixture(tenant)
    %{tenant: tenant, user: user, account: {:tenant, tenant.id, user.id}}
  end

  test "secret, codes and URI have the documented shape", %{account: account} do
    {:ok, %{secret: secret, recovery_codes: codes, uri: uri}} = TOTP.begin(account)
    assert byte_size(Base.decode32!(secret, padding: false)) == 20
    assert length(codes) == 10
    assert Enum.all?(codes, &Regex.match?(~r/^[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}$/, &1))
    assert uri =~ "otpauth://totp/ReviewRelay%3A"
    assert uri =~ "issuer=ReviewRelay&algorithm=SHA1&digits=6&period=30"
    assert TOTP.match_step(secret, totp_code(secret, 1)) != nil
    assert TOTP.match_step(secret, totp_code(secret, 3)) == nil
    assert TOTP.match_step(secret, "12345") == nil
  end

  test "pending enrollment stores the secret and recovery codes encrypted with the tenant key",
       %{tenant: tenant, user: user, account: account} do
    {:ok, %{secret: secret, recovery_codes: codes}} = TOTP.begin(account)
    stored = reload_user(tenant, user)
    assert "v2t." <> _ = stored.totp_secret_encrypted
    refute stored.recovery_codes_json =~ hd(codes)
    assert %{secret: ^secret, recovery_codes: ^codes} = TOTP.pending(account)
    refute stored.totp_enabled
    assert is_nil(stored.mfa_updated_at)
  end

  test "a TOTP step is accepted only once (replay guard) and recovery codes are single-use", %{account: account} do
    {secret, codes} = enable_totp!(account)
    code = totp_code(secret)
    assert TOTP.verify(account, code)
    refute TOTP.verify(account, code), "TOTP code was replayed"

    [recovery | _] = codes
    assert TOTP.verify(account, String.downcase(recovery))
    refute TOTP.verify(account, recovery), "Recovery code worked twice"
    refute TOTP.verify(account, "0000-0000-0000")
  end

  test "server administrators use control-scoped encryption" do
    admin = server_admin_fixture()
    {:ok, _} = TOTP.begin({:server, admin.id})
    assert "v2c." <> _ = ReviewRelay.Auth.ServerAdmins.get(admin.id).totp_secret_encrypted
  end

  test "disable clears the secret and rotates mfa_updated_at", %{tenant: tenant, user: user, account: account} do
    enable_totp!(account)
    before = reload_user(tenant, user).mfa_updated_at
    assert :ok = TOTP.disable(account)
    stored = reload_user(tenant, user)
    refute stored.totp_enabled
    assert is_nil(stored.totp_secret_encrypted)
    assert DateTime.compare(stored.mfa_updated_at, before) != :lt
    assert TOTP.verify(account, "anything"), "without 2FA the second factor is not required"
  end
end
