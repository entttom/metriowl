defmodule ReviewRelay.Sales.Security.ObanBehaviourTest do
  @moduledoc """
  QA: the sync job is unique per tenant (no pile-up behind a slow or snoozed job), cancels for unknown or disabled
  tenants, never loops tightly on rate limits (snooze with a floor) and never touches another tenant's sources.
  """
  use ReviewRelay.DataCase, async: false
  use Oban.Testing, repo: ReviewRelay.Repo

  import ReviewRelay.SalesAppleFixtures

  alias ReviewRelay.Sales.Apple.Client
  alias ReviewRelay.Sales.{SalesSource, Sync}
  alias ReviewRelay.Workers.SalesSync

  setup do
    Client.reset_rate()
    :ok
  end

  test "enqueueing twice, forced or not, leaves exactly one job per tenant" do
    a = TestTenants.a()
    b = TestTenants.b()

    assert {:ok, %{conflict?: false}} = SalesSync.enqueue_now(a.id, true)
    assert {:ok, %{conflict?: true}} = SalesSync.enqueue_now(a.id, false)
    assert {:ok, %{conflict?: true}} = SalesSync.enqueue_now(a.id, true)
    assert {:ok, %{conflict?: false}} = SalesSync.enqueue_now(b.id, true)

    jobs = all_enqueued(worker: SalesSync)
    assert length(jobs) == 2
    assert Enum.map(jobs, & &1.max_attempts) |> Enum.uniq() == [3]
  end

  test "unknown tenants and malformed args cancel instead of retrying forever" do
    assert {:cancel, _} = perform_job(SalesSync, %{"tenant_id" => "11111111-2222-3333-4444-555555555555"})
    assert {:cancel, _} = perform_job(SalesSync, %{"tenant_id" => "../../etc"})
  end

  test "a rate limited source snoozes the job with a floor of one minute and makes no request" do
    tenant = TestTenants.a()
    %{source: source} = setup_source(tenant, %{history_from: Date.add(ReviewRelay.Sales.Filters.pacific_today(), -3)})

    in_five_seconds = DateTime.add(DateTime.utc_now(), 5, :second)

    source
    |> Ash.Changeset.for_update(
      :update,
      %{rate_limited_until: in_five_seconds},
      ReviewRelay.Tenancy.system_opts(tenant.id)
    )
    |> Ash.update!(ReviewRelay.Tenancy.system_opts(tenant.id))

    stub_apple(fn _ -> flunk("a rate limited source must not be requested") end)

    summary = Sync.pass(tenant.id, skip_analysis: true)
    assert is_integer(summary.snooze) and summary.snooze >= 60 and summary.snooze <= 3600
    assert requests() == []
    assert Ash.get!(SalesSource, source.id, ReviewRelay.Tenancy.system_opts(tenant.id)).rate_limited_until
  end

  test "a pass for one tenant never touches the sources of another" do
    a = TestTenants.a()
    b = TestTenants.b()
    %{source: source_b} = setup_source(b, %{history_from: Date.add(ReviewRelay.Sales.Filters.pacific_today(), -2)})

    stub_apple(fn _ -> {:status, 404} end)
    Sync.pass(a.id, skip_analysis: true)
    assert requests() == []

    reloaded = Ash.get!(SalesSource, source_b.id, ReviewRelay.Tenancy.system_opts(b.id))
    assert reloaded.status == "new" and is_nil(reloaded.last_sync_started_at)
  end
end
