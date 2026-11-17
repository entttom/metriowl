defmodule ReviewRelay.Sales.DashboardFiltersTest do
  @moduledoc """
  The filters added with the customisable dashboards: a relative period, the product kind and the activity of an app,
  plus the platforms every app row names.
  """
  use ReviewRelay.DataCase

  import ReviewRelay.SalesIntelFixtures

  alias ReviewRelay.Sales.{Filters, Metrics}
  alias ReviewRelay.{SalesFixtures, TestTenants}
  alias ReviewRelayWeb.SalesLive.State

  @today ~D[2026-11-04]
  @opts [today: @today]
  @from ~D[2026-10-26]
  @to ~D[2026-11-01]

  defp norm(params), do: Filters.normalize_filters(params, today: @today)

  describe "normalisation" do
    test "a relative period wins over from/to and stays relative in the params" do
      f = norm(%{"period" => "7", "from" => "2020-01-01", "to" => "2020-02-01"})
      assert {f.from, f.to, f.period} == {~D[2026-10-28], ~D[2026-11-03], 7}
      assert Filters.to_params(f) == %{"period" => "7", "granularity" => "day", "compare" => "previous_period"}
      assert norm(Filters.to_params(f)) == f
    end

    test "unknown periods, kinds and activities are dropped" do
      f = norm(%{"period" => "8", "kind" => "bundle", "activity" => "everything"})
      assert {f.period, f.kind, f.activity} == {nil, nil, nil}
      f = norm(%{"period" => " 90 ", "kind" => "IAP", "activity" => "Revenue"})
      assert {f.period, f.kind, f.activity} == {90, "iap", "revenue"}
      assert Filters.kind_values("subscription") == ["subscription"]
    end

    test "non-financial actors get the activity filter without money" do
      tenant = TestTenants.a()
      viewer = SalesFixtures.actor_for(tenant, "viewer")
      admin = SalesFixtures.actor_for(tenant, "admin")
      assert State.parse(%{"activity" => "revenue"}, viewer).activity == "active"
      assert State.parse(%{"activity" => "revenue"}, admin).activity == "revenue"
      assert State.parse(%{}, viewer).activity == nil
    end

    test "a changed date drops the relative period, other changes keep it" do
      tenant = TestTenants.a()
      admin = SalesFixtures.actor_for(tenant, "admin")
      current = State.parse(%{"period" => "30"}, admin)

      kept = State.from_form(%{"country" => "DE", "_target" => ["country"]}, current)
      assert kept["period"] == "30"

      dropped = State.from_form(%{"from" => "2026-09-01", "to" => "2026-09-30", "_target" => ["from"]}, current)
      refute Map.has_key?(dropped, "period")
      assert dropped["from"] == "2026-09-01"
    end
  end

  describe "metrics" do
    setup do
      tenant = TestTenants.a()
      active = app_fixture(tenant, %{name: "Active", apple_id: "901"})
      free = app_fixture(tenant, %{name: "Free only", apple_id: "902"})
      quiet = app_fixture(tenant, %{name: "Quiet", apple_id: "903"})
      source = source!(tenant)

      download_series(tenant, source, active, @from, @to, 5)
      sales_series(tenant, source, active, @from, @to, 2, price: "1.00")
      download_series(tenant, source, free, @from, @to, 3, %{proceeds: nil, customer_total: nil, platform: "macos"})
      insert_daily(tenant, source, free, [%{report_date: @from, kind: "download", units: 1, platform: "tvos"}])

      ReviewRelay.Fixtures.create!(tenant, ReviewRelay.Reviews.ReleaseNote, %{
        app_id: quiet.id,
        version: "1.0",
        platform: "VISION_OS",
        source: "app_store",
        notes: "",
        released_at: ~U[2025-01-01 10:00:00Z],
        synced_at: ~U[2025-01-01 10:00:00Z]
      })

      %{tenant: tenant, admin: SalesFixtures.actor_for(tenant, "admin"), active: active, free: free, quiet: quiet}
    end

    defp f(extra), do: filters(Map.merge(%{from: @from, to: @to}, extra))

    test "activity hides apps without downloads, units or money", %{admin: admin} do
      names = fn filters -> admin |> Metrics.apps_overview(filters, @opts) |> Enum.map(& &1.app.name) end

      assert names.(f(%{})) == ["Active", "Free only", "Quiet"]
      assert names.(f(%{activity: "active"})) == ["Active", "Free only"]
      assert names.(f(%{activity: "revenue"})) == ["Active"]
    end

    test "every app row names its platforms from sales rows and releases", %{admin: admin} do
      rows = admin |> Metrics.apps_overview(f(%{}), @opts) |> Map.new(&{&1.app.name, &1.platforms})
      assert rows["Active"] == ["ios"]
      assert rows["Free only"] == ["macos", "tvos"]
      assert rows["Quiet"] == ["visionos"]
    end

    test "the product kind restricts the sales rows", %{admin: admin} do
      all = Metrics.overview(admin, f(%{}), @opts).kpis.current
      apps_only = Metrics.overview(admin, f(%{kind: "app"}), @opts).kpis.current
      iap_only = Metrics.overview(admin, f(%{kind: "iap"}), @opts).kpis.current

      assert all.downloads == apps_only.downloads
      assert apps_only.units_sold in [0, nil]
      assert iap_only.downloads in [0, nil]
      assert iap_only.units_sold == all.units_sold

      products = Metrics.by_product(admin, f(%{kind: "iap"}), @opts)
      assert Enum.all?(products, &(&1.kind == "iap"))
    end
  end
end
