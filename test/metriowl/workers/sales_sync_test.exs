defmodule MetriOwl.Workers.SalesSyncTest do
  use MetriOwl.DataCase, async: false
  use Oban.Testing, repo: MetriOwl.Repo

  alias MetriOwl.Workers.SalesSync

  test "runs the sync of an enabled tenant" do
    a = TestTenants.a()
    assert :ok = perform_job(SalesSync, %{"tenant_id" => a.id})
    assert :ok = perform_job(SalesSync, %{"tenant_id" => a.id, "force" => true})
  end

  test "an unknown or disabled tenant cancels the job" do
    assert {:cancel, :tenant_disabled} = perform_job(SalesSync, %{"tenant_id" => "does-not-exist"})
  end

  test "jobs are unique per tenant while queued, whatever the force flag" do
    a = TestTenants.a()
    b = TestTenants.b()
    assert {:ok, %Oban.Job{conflict?: false}} = a.id |> SalesSync.job() |> Oban.insert()
    assert {:ok, %Oban.Job{conflict?: true}} = SalesSync.enqueue_now(a.id)
    assert {:ok, %Oban.Job{conflict?: false}} = b.id |> SalesSync.job() |> Oban.insert()
    assert_enqueued(worker: SalesSync, queue: "sales", args: %{tenant_id: a.id})
  end

  test "asking for a sync brings a waiting job forward to now" do
    a = TestTenants.a()
    {:ok, waiting} = %{tenant_id: a.id} |> SalesSync.new(schedule_in: 3600) |> Oban.insert()

    assert {:ok, %Oban.Job{conflict?: true, id: id}} = SalesSync.enqueue_now(a.id)
    assert id == waiting.id
    assert [job] = all_enqueued(worker: SalesSync)
    assert DateTime.diff(job.scheduled_at, DateTime.utc_now(), :second) <= 0

    # the scheduler's tick leaves a waiting job alone
    assert {:ok, %Oban.Job{conflict?: true}} = SalesSync.new(%{tenant_id: a.id}) |> Oban.insert()
  end

  test "the scheduler's plain args are accepted (no force key)" do
    a = TestTenants.a()
    assert {:ok, %Oban.Job{max_attempts: 3}} = SalesSync.new(%{tenant_id: a.id}) |> Oban.insert()
  end
end
