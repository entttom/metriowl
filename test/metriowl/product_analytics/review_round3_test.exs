defmodule MetriOwl.ProductAnalytics.ReviewRound3Test do
  use MetriOwl.DataCase, async: false

  import MetriOwl.Fixtures
  import MetriOwl.ProductAnalyticsFixtures

  alias MetriOwl.ProductAnalytics.{Events, Filters, JSON}
  alias MetriOwl.TestTenants

  setup do
    tenant = TestTenants.a()
    app = app_fixture(tenant)
    %{tenant: tenant, app: app, key: key_fixture(tenant, app), admin: admin_actor(tenant)}
  end

  test "hourly event series applies the property filter", %{admin: admin, app: app, key: key} do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    at = DateTime.add(now, -600)

    ingest!(
      key,
      [
        swift_event("tap", at: at, session_id: "1", props: %{"screen" => "a"}),
        swift_event("tap", at: at, session_id: "1", props: %{"screen" => "b"})
      ],
      now: now
    )

    filters =
      Filters.parse(%{"app" => app.id, "range" => "24h", "event" => "tap", "prop_key" => "screen", "prop_value" => "a"})

    assert filters.granularity == :hour
    assert admin |> Events.series_buckets(filters) |> Enum.map(& &1.events) |> Enum.sum() == 1
  end

  test "event properties keep their names in REST/MCP results" do
    assert JSON.camelize(%{event_name: "x", props: %{"screen_name" => 1}}) ==
             %{"eventName" => "x", "props" => %{"screen_name" => 1}}
  end

  test "NUL and invalid UTF-8 in filter parameters are ignored" do
    assert Filters.parse(%{"device" => <<0>>, "browser" => <<0xFF, 0xFE>>, "version" => "1.0"})
           |> Map.take([:device, :browser, :version]) ==
             %{device: nil, browser: nil, version: "1.0"}
  end
end
