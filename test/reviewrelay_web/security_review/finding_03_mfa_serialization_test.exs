defmodule ReviewRelayWeb.SecurityReview.Finding03MfaSerializationTest do
  # Security review finding 3: the MFA step is serialized and the failure counter is atomic.
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.Fixtures.Auth

  alias ReviewRelay.Auth.{IpThrottle, Login, LoginThrottle}

  test "finding 3: parallel TOTP guesses cannot exceed the account throttle" do
    tenant = TestTenants.a()
    user = user_fixture(tenant)
    {secret, _codes} = enable_totp!({:tenant, tenant.id, user.id})
    wrong = if totp_code(secret) == "000000", do: "111111", else: "000000"

    results =
      1..(LoginThrottle.max_failures() + 6)
      |> Enum.map(fn n ->
        Task.async(fn -> Login.tenant_mfa(tenant.id, user.id, wrong, "203.0.113.#{n}") end)
      end)
      |> Task.await_many(30_000)

    wrong_codes = Enum.count(results, &(&1 == {:error, :wrong_code}))
    throttled = Enum.count(results, &match?({:error, {:throttled, _}}, &1))

    assert wrong_codes == LoginThrottle.max_failures()
    assert throttled == 6
    assert LoginThrottle.status("tenant:#{tenant.id}", user.id).blocked
  end

  test "finding 3: the server MFA step honours the per-IP mfa bucket inside the lock" do
    admin = server_admin_fixture()
    {_secret, _codes} = enable_totp!({:server, admin.id})
    for _ <- 1..IpThrottle.limit("mfa").max, do: IpThrottle.record("mfa", "203.0.113.99")

    assert {:error, {:ip_blocked, _}} = Login.server_mfa(admin.id, "000000", "203.0.113.99")
  end

  test "finding 3: every recorded failure is counted (atomic upsert)" do
    results =
      1..12
      |> Enum.map(fn _ -> Task.async(fn -> LoginThrottle.record_failure("finding-3", "acct") end) end)
      |> Task.await_many(30_000)

    assert results |> Enum.map(& &1.failures) |> Enum.sort() == Enum.to_list(1..12)
    assert LoginThrottle.status("finding-3", "acct").blocked

    for _ <- 1..IpThrottle.limit("mfa").max, do: IpThrottle.record("mfa", "203.0.113.98")
    assert IpThrottle.status("mfa", "203.0.113.98").blocked
  end
end
