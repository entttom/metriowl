defmodule MetriOwl.ProductAnalytics.DashboardLayoutTest do
  use MetriOwl.DataCase, async: false

  import MetriOwl.Fixtures

  alias MetriOwl.ProductAnalytics.DashboardLayout
  alias MetriOwl.TestTenants

  test "normalise, move, events and per-user storage" do
    layout = DashboardLayout.normalize([%{"id" => "countries", "width" => "full"}, %{"id" => "nope"}])
    assert hd(layout).id == "countries" and hd(layout).width == "full"
    assert length(layout) == length(DashboardLayout.ids())
    assert [_, %{id: "countries"} | _] = DashboardLayout.move(layout, "countries", "down")
    assert DashboardLayout.move(layout, "unknown", "down") == layout

    layout = DashboardLayout.put_events(layout, ["a", "b", "a", ""])
    assert DashboardLayout.events(layout) == ["a", "b"]

    tenant = TestTenants.a()
    admin = actor(tenant, TestTenants.admin(tenant))
    DashboardLayout.save(admin, layout)
    assert DashboardLayout.events(DashboardLayout.get(admin)) == ["a", "b"]

    # another user of the same tenant does not see it
    other = actor(tenant, user_fixture(tenant))
    assert DashboardLayout.events(DashboardLayout.get(other)) == []
  end

  test "an API token reads and stores the layout of its own user" do
    tenant = TestTenants.a()
    user = user_fixture(tenant)
    web = actor(tenant, user)
    token = %{web | kind: :api_token, scopes: ["dashboards:write"]}

    DashboardLayout.save(token, DashboardLayout.put_events(DashboardLayout.default(), ["signup"]))
    assert DashboardLayout.events(DashboardLayout.get(web)) == ["signup"]
    assert DashboardLayout.events(DashboardLayout.get(token)) == ["signup"]

    other = actor(tenant, user_fixture(tenant))
    assert DashboardLayout.events(DashboardLayout.get(other)) == []
  end
end
