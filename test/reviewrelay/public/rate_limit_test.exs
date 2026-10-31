defmodule ReviewRelay.Public.RateLimitTest do
  @moduledoc "Failure counters of public endpoints (`src/lib/public-rate-limit.ts`)."
  use ReviewRelay.DataCase, async: true

  alias ReviewRelay.Public.{PublicRateLimit, RateLimit}
  alias ReviewRelay.TestTenants

  setup do
    %{tenant_id: TestTenants.a().id}
  end

  test "locks after max attempts and reports retry-after", %{tenant_id: tenant_id} do
    limits = [max_attempts: 3, window_ms: 60_000, lock_ms: 120_000]
    assert %{allowed: true, attempts: 0} = RateLimit.status(tenant_id, "k", limits)
    assert %{allowed: true, attempts: 1} = RateLimit.record_failure(tenant_id, "k", limits)
    assert %{allowed: true, attempts: 2} = RateLimit.record_failure(tenant_id, "k", limits)
    assert %{allowed: false, attempts: 3, retry_after_seconds: retry} = RateLimit.record_failure(tenant_id, "k", limits)
    assert retry in 119..120
    # Further failures while locked change nothing.
    assert %{allowed: false, attempts: 3} = RateLimit.record_failure(tenant_id, "k", limits)
  end

  test "an expired window resets the counter", %{tenant_id: tenant_id} do
    opts = ReviewRelay.Tenancy.system_opts(tenant_id)

    PublicRateLimit
    |> Ash.Changeset.for_create(:create, %{
      rate_key: "old",
      attempts: 5,
      window_started_at: DateTime.add(DateTime.utc_now(), -3600)
    })
    |> Ash.create!(opts)

    assert %{allowed: true, attempts: 0} = RateLimit.status(tenant_id, "old", window_ms: 60_000)
    assert Ash.get!(PublicRateLimit, "old", Keyword.put(opts, :not_found_error?, false)) == nil
  end

  test "limits are clamped like in the Node.js version", %{tenant_id: tenant_id} do
    assert %{max_attempts: 1, window_ms: 10_000, lock_ms: 10_000} =
             RateLimit.status(tenant_id, "x", max_attempts: 0, window_ms: 1, lock_ms: 1)

    assert %{max_attempts: 10_000, window_ms: 86_400_000} =
             RateLimit.status(tenant_id, "x", max_attempts: 99_999, window_ms: 10 ** 12)
  end

  test "clear and clear_prefix", %{tenant_id: tenant_id} do
    for key <- ["share:1", "share:1:ip:a", "share:1:ip:b", "share:2:ip:a"], do: RateLimit.record_failure(tenant_id, key)
    RateLimit.clear_prefix(tenant_id, "share:1:ip:")
    RateLimit.clear(tenant_id, "share:1")
    keys = PublicRateLimit |> Ash.read!(ReviewRelay.Tenancy.system_opts(tenant_id)) |> Enum.map(& &1.rate_key)
    assert keys == ["share:2:ip:a"]
  end

  test "policies: counters are invisible to tenant users", %{tenant_id: tenant_id} do
    RateLimit.record_failure(tenant_id, "k")
    tenant = TestTenants.a()
    assert [] = Ash.read!(PublicRateLimit, ReviewRelay.Fixtures.as(tenant, TestTenants.admin(tenant)))
  end
end
