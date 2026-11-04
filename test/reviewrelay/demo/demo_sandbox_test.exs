defmodule ReviewRelay.DemoSandboxTest do
  # Per-visitor demo sandboxes (ReviewRelay.DemoMode.Sandbox) and their anonymous statistics
  # (ReviewRelay.DemoMode.Stats).
  use ReviewRelay.DataCase, async: false

  alias ReviewRelay.DemoMode.{Sandbox, Stats}
  alias ReviewRelay.{Repo, Tenancy, Tenants, UserError}
  alias ReviewRelay.Workers.DemoSandboxes

  @meta %{referrer_host: "reviewrelay.org", utm_source: "website", device: "desktop", locale: "de"}

  setup do
    Application.put_env(:reviewrelay, :demo_mode, true)
    Application.put_env(:reviewrelay, :demo_sandbox, pool_size: 1, max_active: 3)

    on_exit(fn ->
      Application.put_env(:reviewrelay, :demo_mode, false)
      Application.delete_env(:reviewrelay, :demo_sandbox)
    end)
  end

  defp schema_exists?(tenant_id) do
    %{rows: rows} =
      Repo.query!("SELECT 1 FROM information_schema.schemata WHERE schema_name = $1", [Tenancy.prefix(tenant_id)])

    rows != []
  end

  test "each visitor gets an own sandbox with own accounts, nothing shared" do
    assert {:ok, a} = Sandbox.claim(@meta)
    assert {:ok, b} = Sandbox.claim(@meta)
    refute a.tenant_id == b.tenant_id

    {:ok, tenant_a} = Tenants.get(a.tenant_id)
    assert Sandbox.sandbox_slug?(tenant_a.slug)
    assert a.visit.utm_source == "website" and a.visit.referrer_host == "reviewrelay.org"

    admin_a = Sandbox.user_for_role(a.tenant_id, "admin")
    assert admin_a == a.user_id
    refute admin_a == b.user_id

    for role <- ~w(admin editor viewer), do: assert(is_binary(Sandbox.user_for_role(a.tenant_id, role)))
    assert Sandbox.user_for_role(a.tenant_id, "owner") == nil

    # The demo data is there; the accounts are not the public shared demo accounts.
    assert Repo.aggregate("reviews", :count, prefix: Tenancy.prefix(a.tenant_id)) > 100
    assert ReviewRelay.LoginDirectory.candidates("admin@demo.test") |> Enum.all?(&(&1.tenant_id != a.tenant_id))
    assert Sandbox.active_count() == 2
  end

  test "the pool is refilled and a claim takes a ready sandbox" do
    assert Sandbox.refill() == 1
    assert Sandbox.pool_count() == 1
    assert Sandbox.refill() == 0

    [pooled] = Repo.all(Ecto.Query.from(t in "tenants", where: like(t.slug, "demo-s-%"), select: t.id))
    assert {:ok, %{tenant_id: ^pooled}} = Sandbox.claim(@meta)
    assert Sandbox.pool_count() == 0
  end

  test "claims are refused while max_active sandboxes are in use" do
    Application.put_env(:reviewrelay, :demo_sandbox, pool_size: 0, max_active: 1)
    assert {:ok, _} = Sandbox.claim(@meta)
    assert {:error, %UserError{en: "Too many demos are running right now." <> _}} = Sandbox.claim(@meta)
  end

  # Three sandboxes are seeded here; each seed now also generates the synthetic sales/ASO data (about 20 s per sandbox).
  @tag timeout: 240_000
  test "expired and idle sandboxes are deleted, the visit stays for the statistics" do
    {:ok, %{visit: visit, tenant_id: tenant_id}} = Sandbox.claim(@meta)
    {:ok, %{visit: idle, tenant_id: idle_tenant}} = Sandbox.claim(@meta)
    {:ok, %{tenant_id: fresh_tenant}} = Sandbox.claim(@meta)

    Repo.query!("UPDATE demo_visits SET expires_at = now() - interval '1 minute' WHERE id = $1::text::uuid", [visit.id])
    Repo.query!("UPDATE demo_visits SET last_seen_at = now() - interval '4 hours' WHERE id = $1::text::uuid", [idle.id])

    assert Sandbox.expire_due() == 2
    refute schema_exists?(tenant_id) or schema_exists?(idle_tenant)
    assert {:ok, nil} = Tenants.get(tenant_id)
    assert schema_exists?(fresh_tenant)

    assert %{rows: [[2]]} = Repo.query!("SELECT count(*) FROM demo_visits WHERE ended_at IS NOT NULL")
    assert Sandbox.active_visit(tenant_id) == nil
  end

  test "reset moves the visit to a fresh sandbox and deletes the old one" do
    {:ok, %{visit: visit, tenant_id: old}} = Sandbox.claim(@meta)
    assert {:ok, %{visit: moved, tenant_id: new, user_id: user_id}} = Sandbox.reset(visit)

    assert moved.id == visit.id
    refute new == old
    refute schema_exists?(old)
    assert user_id == Sandbox.user_for_role(new, "admin")
  end

  test "the maintenance job only runs in demo mode" do
    assert :ok = DemoSandboxes.perform(%Oban.Job{args: %{}})
    assert Sandbox.pool_count() == 1

    Application.put_env(:reviewrelay, :demo_mode, false)
    assert {:cancel, :demo_mode_disabled} = DemoSandboxes.perform(%Oban.Job{args: %{}})
  end

  describe "statistics" do
    test "page views, actions and heartbeats are counted per visit" do
      {:ok, %{visit: visit}} = Sandbox.claim(@meta)

      Stats.page_view(visit.id, "/reviews/0b9a3c3e-1111-4222-8333-444455556666")
      Stats.page_view(visit.id, "/reviews?status=new")
      Stats.action(visit.id, "compose", %{"intent" => "ai", "body" => "secret text"})
      Stats.action(visit.id, "validate", %{})
      Stats.action(visit.id, "publish", %{})

      Repo.query!("UPDATE demo_visits SET last_seen_at = now() - interval '40 seconds' WHERE id = $1::text::uuid", [
        visit.id
      ])

      Stats.heartbeat(visit.id)

      Repo.query!("UPDATE demo_visits SET last_seen_at = now() - interval '2 hours' WHERE id = $1::text::uuid", [
        visit.id
      ])

      Stats.heartbeat(visit.id)

      %{rows: [[pages, actions, active]]} =
        Repo.query!("SELECT page_views, actions, active_seconds FROM demo_visits WHERE id = $1::text::uuid", [visit.id])

      assert {pages, actions} == {2, 2}
      # 40 s plus at most 90 s for the beat after two hours in the background.
      assert active in 129..131

      stats = Stats.dashboard(30)
      assert stats.totals.visitors == 1
      assert stats.totals.bounce_rate == 0
      assert Enum.map(stats.pages, & &1.name) |> Enum.sort() == ["/reviews", "/reviews/:id"]
      assert Enum.map(stats.actions, & &1.name) |> Enum.sort() == ["compose:ai", "publish"]
      assert stats.funnel == [started: 1, explored: 0, acted: 1, ai_draft: 1, published: 1]
      assert [%{key: "website", count: 1}] = stats.sources
      assert stats.live.active == 1 and stats.live.online == 1
    end

    test "meta keeps the referrer host only, classifies the device and never stores the user agent" do
      meta =
        Stats.meta(
          %{"ref" => "https://www.google.com/search?q=reviewrelay", "utm_campaign" => String.duplicate("x", 200)},
          "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) Mobile/15E148",
          "en",
          "app.reviewrelay.org"
        )

      assert meta.referrer_host == "google.com"
      assert meta.device == "mobile"
      assert meta.locale == "en"
      assert String.length(meta.utm_campaign) == 80

      assert Stats.meta(%{"ref" => "https://app.reviewrelay.org/login"}, nil, "de", "app.reviewrelay.org").referrer_host ==
               nil

      assert Stats.device("Mozilla/5.0 (iPad; CPU OS 18_0)") == "tablet"
      assert Stats.device("Mozilla/5.0 (Macintosh; Intel Mac OS X 15_0)") == "desktop"
    end

    test "old events are pruned" do
      {:ok, %{visit: visit}} = Sandbox.claim(@meta)
      Stats.page_view(visit.id, "/")
      Repo.query!("UPDATE demo_events SET occurred_at = now() - interval '91 days'")
      assert Stats.prune() == 1
    end
  end
end
