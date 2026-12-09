defmodule MetriOwl.Workers.SchedulerTest do
  # Port of the worker scheduling checks of src/scripts/tenancy-test.ts ("worker schedules are per tenant").
  use MetriOwl.DataCase, async: false
  use Oban.Testing, repo: MetriOwl.Repo

  alias MetriOwl.Workers.{Delivery, Processing, Scheduler, StorePoll}

  setup do
    Ecto.Adapters.SQL.Sandbox.allow(MetriOwl.Repo, self(), Process.whereis(Scheduler))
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

  test "closing messages of known issues are scheduled every 60 s per tenant" do
    a = TestTenants.a()
    :ok = Scheduler.tick(1_000_000)
    assert_enqueued(worker: MetriOwl.Workers.SupportKnownIssues, args: %{tenant_id: a.id})
    Repo.delete_all(Oban.Job)

    :ok = Scheduler.tick(1_000_030)
    refute_enqueued(worker: MetriOwl.Workers.SupportKnownIssues, args: %{tenant_id: a.id})
    :ok = Scheduler.tick(1_000_061)
    assert_enqueued(worker: MetriOwl.Workers.SupportKnownIssues, args: %{tenant_id: a.id})
  end

  test "jobs are unique per tenant while queued" do
    :ok = Scheduler.tick(1_000_000)
    :ok = Scheduler.tick(1_000_016)
    a = TestTenants.a()
    assert length(all_enqueued(worker: Delivery, args: %{tenant_id: a.id})) == 1
  end

  test "a disabled tenant is cancelled instead of processed" do
    {:ok, tenant} = MetriOwl.Tenants.get_by_slug("tenant-b")
    {:ok, _} = MetriOwl.Tenants.set_enabled(tenant, false)

    assert {:cancel, :tenant_disabled} = perform_job(Delivery, %{tenant_id: tenant.id})
    assert {:cancel, :tenant_disabled} = perform_job(Processing, %{tenant_id: tenant.id})
  end

  test "worker.ts processingRunning: no store poll while a processing pass of the tenant is queued or running" do
    a = TestTenants.a()
    assert {:ok, %Oban.Job{conflict?: false}} = Oban.insert(Processing.job(a.id, %{}))
    assert {:ok, %Oban.Job{conflict?: true}} = Oban.insert(StorePoll.job(a.id, %{}))
    assert {:ok, %Oban.Job{conflict?: true}} = StorePoll.enqueue_now(a.id)
    assert {:ok, %Oban.Job{conflict?: true}} = Oban.insert(Processing.job(a.id, %{hourly: true}))

    # the other tenant and the delivery lane are not affected
    b = TestTenants.b()
    assert {:ok, %Oban.Job{conflict?: false}} = Oban.insert(StorePoll.job(b.id, %{}))
    assert {:ok, %Oban.Job{conflict?: false}} = Oban.insert(Delivery.new(%{tenant_id: a.id}))

    # executing counts as well (one pass at a time)
    Repo.update_all(Oban.Job, set: [state: "executing"])
    assert {:ok, %Oban.Job{conflict?: true}} = Oban.insert(StorePoll.job(a.id, %{}))
    assert {:ok, %Oban.Job{conflict?: true}} = Oban.insert(Processing.job(b.id, %{}))
  end

  test "clocks and poll_at only advance when the job was inserted (a dropped duplicate keeps them due)" do
    a = TestTenants.a()
    # a pass of tenant A is still running: the first tick cannot insert the poll
    {:ok, running} = Oban.insert(Processing.job(a.id, %{}))
    Repo.update_all(Oban.Job, set: [state: "executing"])

    :ok = Scheduler.tick(1_000_000)
    refute_enqueued(worker: StorePoll, args: %{tenant_id: a.id})
    state = :sys.get_state(Scheduler)
    assert %{poll_at: 0, processing_at: 0, clocks: clocks} = state.tenants[a.id]
    assert Enum.all?(clocks, fn {_k, v} -> v == 0 end)
    # tenant B was scheduled normally
    assert state.tenants[TestTenants.b().id].poll_at == 1_000_000

    # once the pass finished, the next tick (5 s later, not 60 s) enqueues the poll with every clock due
    Repo.delete!(running)
    :ok = Scheduler.tick(1_000_005)
    assert [job] = all_enqueued(worker: StorePoll, args: %{tenant_id: a.id})
    assert job.args["clocks"]["hourly"] == true and job.args["clocks"]["restore_test"] == true
    assert %{poll_at: 1_000_005, processing_at: 1_000_005} = :sys.get_state(Scheduler).tenants[a.id]
  end

  test "worker clocks: real booleans survive the job args round trip into the passes" do
    a = TestTenants.a()
    {:ok, job} = Oban.insert(Processing.job(a.id, %{hourly: true, restore_test: true}))
    job = Repo.reload!(job)

    assert MetriOwl.Workers.TenantJob.clocks(job.args) == %{hourly: true, restore_test: true}

    assert MetriOwl.Workers.TenantJob.clocks(%{"clocks" => %{"hourly" => "true", "nope" => true}}) == %{
             hourly: false
           }
  end

  test "an enabled tenant runs the passes without raising" do
    a = TestTenants.a()
    assert :ok = perform_job(Delivery, %{tenant_id: a.id})
    assert :ok = perform_job(Processing, %{tenant_id: a.id, clocks: %{hourly: true, advanced: true}})
    assert :ok = perform_job(StorePoll, %{tenant_id: a.id, clocks: %{release_notes: true}})
  end
end
