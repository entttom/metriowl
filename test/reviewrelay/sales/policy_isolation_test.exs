defmodule ReviewRelay.Sales.PolicyIsolationTest do
  @moduledoc "Tenant isolation and app scoping of the sales tables (contract: docs/inventory/sales.md, Policies)."
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.SalesFixtures
  require Ash.Query

  alias ReviewRelay.ASO.AsoListing
  alias ReviewRelay.Sales.{SalesDaily, SalesEngagement, SalesFact, SalesInsight, SalesSource}
  alias ReviewRelay.Tenancy

  setup do
    a = TestTenants.a()
    b = TestTenants.b()
    %{a: a, b: b}
  end

  describe "tenant isolation" do
    test "an admin of tenant B sees none of the sales facts, sources and listings of tenant A", %{a: a, b: b} do
      app_a = app_fixture(a)
      source_a = source_fixture(a)
      fact_fixture(a, source_a, app_a)
      listing_fixture(a, app_a)

      admin_b = actor(b, TestTenants.admin(b))

      assert {:ok, []} = read_as(admin_b, SalesFact)
      assert {:ok, []} = read_as(admin_b, SalesSource)
      assert {:ok, []} = read_as(admin_b, AsoListing)
    end

    test "an admin of tenant A cannot read tenant B by passing B's schema", %{a: a, b: b} do
      app_b = app_fixture(b)
      source_b = source_fixture(b)
      fact_fixture(b, source_b, app_b)
      listing_fixture(b, app_b)

      admin_a = actor(a, TestTenants.admin(a))
      other_schema = Tenancy.prefix(b.id)

      for resource <- [SalesFact, SalesSource, AsoListing, SalesInsight] do
        assert nothing_visible?(Ash.read(resource, actor: admin_a, tenant: other_schema)),
               "#{inspect(resource)} leaked across tenants"
      end
    end

    test "an admin of tenant A cannot write into tenant B", %{a: a, b: b} do
      admin_a = actor(a, TestTenants.admin(a))

      assert {:error, _} =
               SalesSource
               |> Ash.Changeset.for_create(:create, %{name: "x", vendor_number: "12345678"},
                 actor: admin_a,
                 tenant: Tenancy.prefix(b.id)
               )
               |> Ash.create()
    end

    test "the same vendor number may exist in two tenants", %{a: a, b: b} do
      source_fixture(a, %{vendor_number: "99999999"})
      assert %SalesSource{} = source_fixture(b, %{vendor_number: "99999999"})
    end
  end

  describe "app scope" do
    setup %{a: a} do
      app_x = app_fixture(a, %{name: "App X"})
      app_y = app_fixture(a, %{name: "App Y"})
      source = source_fixture(a)
      %{app_x: app_x, app_y: app_y, source: source}
    end

    test "a viewer restricted to app X cannot read facts of app Y", ctx do
      %{a: a, app_x: x, app_y: y, source: source} = ctx
      fact_x = fact_fixture(a, source, x)
      _fact_y = fact_fixture(a, source, y)
      viewer = actor_for(a, "viewer", apps: [x])

      assert {:ok, [seen]} = read_as(viewer, SalesFact)
      assert seen.id == fact_x.id
      assert {:ok, []} = read_as(viewer, SalesFact, fn query -> Ash.Query.filter(query, app_id == ^y.id) end)
    end

    test "facts without an app (unassigned) are only visible to users with access to all apps", ctx do
      %{a: a, app_x: x, source: source} = ctx
      unassigned = fact_fixture(a, source, nil)
      restricted = actor_for(a, "viewer", apps: [x])
      all_apps = actor_for(a, "viewer")

      assert {:ok, []} = read_as(restricted, SalesFact)
      assert {:ok, [seen]} = read_as(all_apps, SalesFact)
      assert seen.id == unassigned.id
    end

    test "daily aggregates, engagement and subscription events follow the app scope", ctx do
      %{a: a, app_x: x, app_y: y, source: source} = ctx
      daily_fixture(a, source, x)
      daily_fixture(a, source, y)
      engagement_fixture(a, source, x)
      engagement_fixture(a, source, y)
      subscription_event_fixture(a, source, x)
      subscription_event_fixture(a, source, y)
      viewer = actor_for(a, "viewer", apps: [y])

      for resource <- [SalesDaily, SalesEngagement, ReviewRelay.Sales.SalesSubscriptionEvent] do
        assert {:ok, [row]} = read_as(viewer, resource)
        assert row.app_id == y.id
      end
    end

    test "insights of an inaccessible app are hidden, workspace-wide sync failures stay visible", ctx do
      %{a: a, app_x: x, app_y: y} = ctx
      insight_x = insight_fixture(a, x)
      _insight_y = insight_fixture(a, y)
      _workspace_totals = insight_fixture(a, nil, %{kind: "downloads_surge"})
      sync_failure = insight_fixture(a, nil, %{kind: "sync_failure", metric: nil, sample_size: 0})
      viewer = actor_for(a, "viewer", apps: [x])

      assert {:ok, rows} = read_as(viewer, SalesInsight)
      assert rows |> Enum.map(& &1.id) |> Enum.sort() == Enum.sort([insight_x.id, sync_failure.id])
    end

    test "sources and imports are admin only, even for editors with access to all apps", ctx do
      %{a: a, source: source} = ctx
      import_fixture(a, source)
      editor = actor_for(a, "editor")
      admin = actor(a, TestTenants.admin(a))

      assert nothing_visible?(read_as(editor, SalesSource))
      assert nothing_visible?(read_as(editor, ReviewRelay.Sales.SalesImport))
      assert {:ok, [_]} = read_as(admin, SalesSource)
      assert {:ok, [_]} = read_as(admin, ReviewRelay.Sales.SalesImport)
    end

    test "server administrators never reach sales data", ctx do
      %{a: a, app_x: x, source: source} = ctx
      fact_fixture(a, source, x)
      server = %ReviewRelay.Actor{kind: :server_admin, server_admin_id: Ash.UUID.generate()}
      assert nothing_visible?(Ash.read(SalesFact, actor: server, tenant: Tenancy.prefix(a.id)))
    end
  end
end
