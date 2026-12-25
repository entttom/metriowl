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

  test "the apps comparison replaces versions and builds in the view of several apps" do
    ids = fn layout, mixed? ->
      layout |> DashboardLayout.visible(DashboardLayout.available(mixed?)) |> Enum.map(& &1.id)
    end

    several = ids.(DashboardLayout.default(), true)
    assert "apps" in several and "versions" not in several and "builds" not in several
    one = ids.(DashboardLayout.default(), false)
    assert "apps" not in one and "versions" in one and "builds" in one

    # a layout stored before the block existed gets it where the versions are
    old = for id <- ~w(kpis versions countries), do: %{"id" => id}
    assert ["kpis", "apps", "versions", "countries" | _] = old |> DashboardLayout.normalize() |> Enum.map(& &1.id)
  end

  test "moving and dragging skip the blocks of the other view and hidden ones" do
    layout =
      ~w(kpis versions builds countries os)
      |> Enum.map(&%{"id" => &1, "hidden" => &1 == "builds"})
      |> DashboardLayout.normalize()

    order = fn layout -> layout |> Enum.map(& &1.id) |> Enum.filter(&(&1 in ~w(kpis versions builds countries os))) end

    up = DashboardLayout.move(layout, "countries", "up", DashboardLayout.available(true) -- ["apps"])
    assert order.(up) == ~w(countries versions builds kpis os)

    assert order.(DashboardLayout.move(layout, "countries", "up", DashboardLayout.available(false))) ==
             ~w(kpis countries builds versions os)

    assert order.(DashboardLayout.reorder(layout, ~w(os countries kpis))) == ~w(os versions builds countries kpis)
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
