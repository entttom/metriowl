defmodule ReviewRelay.Workers.SchedulerTest do
  # Port of the worker scheduling checks of src/scripts/tenancy-test.ts ("worker schedules are per tenant").
  use ReviewRelay.DataCase, async: false
  use Oban.Testing, repo: ReviewRelay.Repo

  alias ReviewRelay.Workers.{Delivery, Processing, Scheduler, StorePoll}

  setup do
    Ecto.Adapters.SQL.Sandbox.allow(ReviewRelay.Repo, self(), Process.whereis(Scheduler))
    :sys.replace_state(Scheduler, fn state -> %{state | tenants: %{}, telegram_at: 0} end)
    :ok
  end

  test "the first tick schedules delivery and a store poll for every enabled tenant" do
    :ok = Scheduler.tick(1_000_000)

    for tenant <- [TestTenants.a(), TestTenants.b()] do
      assert_enqueued(worker: Delivery, args: %{tenant_id: tenant.id})
      assert_enqueued(worker: StorePoll, args: %{tenant_id: tenant.id})
    end
  end

  test "processing runs every 60 s and a poll only when the poll interval elapsed" do
    :ok = Scheduler.tick(1_000_000)
    Repo.delete_all(Oban.Job)

    :ok = Scheduler.tick(1_000_020)
    a = TestTenants.a()
    assert_enqueued(worker: Delivery, args: %{tenant_id: a.id})
    refute_enqueued(worker: Processing, args: %{tenant_id: a.id})

    :ok = Scheduler.tick(1_000_061)
    assert_enqueued(worker: Processing, args: %{tenant_id: a.id})
    refute_enqueued(worker: StorePoll, args: %{tenant_id: a.id})
  end

  test "jobs are unique per tenant while queued" do
    :ok = Scheduler.tick(1_000_000)
    :ok = Scheduler.tick(1_000_016)
    a = TestTenants.a()
    assert length(all_enqueued(worker: Delivery, args: %{tenant_id: a.id})) == 1
  end

  test "a disabled tenant is cancelled instead of processed" do
    {:ok, tenant} = ReviewRelay.Tenants.get_by_slug("tenant-b")
    {:ok, _} = ReviewRelay.Tenants.set_enabled(tenant, false)

    assert {:cancel, :tenant_disabled} = perform_job(Delivery, %{tenant_id: tenant.id})
    assert {:cancel, :tenant_disabled} = perform_job(Processing, %{tenant_id: tenant.id})
  end

  test "an enabled tenant runs the passes without raising" do
    a = TestTenants.a()
    assert :ok = perform_job(Delivery, %{tenant_id: a.id})
    assert :ok = perform_job(Processing, %{tenant_id: a.id, clocks: %{hourly: true, advanced: true}})
    assert :ok = perform_job(StorePoll, %{tenant_id: a.id, clocks: %{release_notes: true}})
  end
end
