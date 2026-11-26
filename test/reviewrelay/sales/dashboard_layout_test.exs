defmodule ReviewRelay.Sales.DashboardLayoutTest do
  use ExUnit.Case, async: true

  alias ReviewRelay.Sales.DashboardLayout, as: L

  test "the default layout has every block, visible and full width" do
    assert Enum.map(L.default(), & &1.id) == L.blocks()
    assert Enum.all?(L.default(), &(&1.width == "full" and not &1.hidden and not &1.collapsed and &1.settings == %{}))
  end

  test "normalize drops unknown and duplicate blocks, appends missing ones and coerces every field" do
    layout =
      L.normalize([
        %{"id" => "apps", "width" => "huge", "hidden" => "yes", "settings" => %{"view" => "table", "top" => "20"}},
        %{"id" => "apps", "width" => "half"},
        %{"id" => "evil<script>"},
        "garbage",
        %{id: "kpis", width: "half", collapsed: true, settings: %{"sort" => "x"}}
      ])

    assert [apps, kpis | rest] = layout

    assert apps == %{
             id: "apps",
             width: "full",
             collapsed: false,
             hidden: false,
             settings: %{"view" => "table", "top" => 20}
           }

    assert kpis == %{id: "kpis", width: "half", collapsed: true, hidden: false, settings: %{}}
    assert Enum.map(rest, & &1.id) == L.blocks() -- ["apps", "kpis"]
  end

  test "invalid settings values fall back to the default" do
    [apps | _] = L.normalize([%{"id" => "apps", "settings" => %{"view" => "chart", "sort" => "revenue", "top" => 7}}])
    assert apps.settings == %{"sort" => "revenue"}
    assert L.setting(apps, "view") == "cards"
    assert L.setting(apps, "top") == 0
    assert L.setting(apps, "unknown") == nil
  end

  test "JSON round trip and invalid JSON" do
    layout = L.update(L.default(), "series", %{width: "half", collapsed: true})
    assert layout |> L.encode() |> L.normalize() == layout
    assert L.normalize("{not json") == L.default()
    assert L.normalize(nil) == L.default()
  end

  test "move swaps with the neighbour among visible blocks and stops at the ends" do
    layout = L.update(L.default(), "stores", %{hidden: true})
    moved = L.move(layout, "series", :up)
    assert Enum.map(moved, & &1.id) |> Enum.take(3) == ["series", "stores", "kpis"]
    assert L.move(layout, "kpis", :up) == layout
    assert L.move(layout, "status", :down) == layout
    assert L.move(layout, "nope", :down) == layout
  end

  test "reorder takes the visible order from a drag and drop and keeps hidden blocks at the end" do
    layout = L.update(L.default(), "combined", %{hidden: true})
    reordered = L.reorder(layout, ["status", "apps", "unknown", "apps", "combined"])
    ids = Enum.map(reordered, & &1.id)
    assert Enum.take(ids, 2) == ["status", "apps"]
    assert List.last(ids) == "combined"
    assert Enum.sort(ids) == Enum.sort(L.blocks())
    assert L.reorder(layout, "nope") == layout
  end

  test "open blocks exclude hidden and collapsed ones" do
    layout = L.default() |> L.update("apps", %{hidden: true}) |> L.update("products", %{collapsed: true})
    open = L.open_ids(layout)
    refute MapSet.member?(open, "apps")
    refute MapSet.member?(open, "products")
    assert MapSet.member?(open, "kpis")
  end

  test "presets are valid layouts" do
    for preset <- L.presets() do
      assert L.normalize(preset.layout) == preset.layout
      assert L.preset(preset.key) == preset
    end

    assert L.preset("nope") == nil
  end

  describe "chart blocks and the overview scope" do
    test "charts are added after the visible blocks, kept by normalize and removed" do
      {:ok, layout, id} = L.add_chart(L.default(), %{"metric" => "earnings", "split" => "country", "top" => "10"})
      assert L.chart?(id)
      assert %{settings: %{"metric" => "earnings", "split" => "country", "top" => 10}} = L.get(layout, id)
      assert L.normalize(Jason.decode!(L.encode(layout))) == layout
      assert L.remove(layout, id) == L.default()
      assert L.remove(layout, "kpis") == layout
    end

    test "unknown chart ids and fixed blocks of the other scope are dropped" do
      layout = L.normalize([%{"id" => "chart-<x>"}, %{"id" => "earnings"}, %{"id" => "chart-ok1"}])
      assert Enum.map(layout, & &1.id) == ["chart-ok1" | L.blocks()]

      home = L.normalize([%{"id" => "apps"}, %{"id" => "goal"}], :home)
      assert Enum.map(home, & &1.id) == ["goal" | L.blocks(:home) -- ["goal"]]
    end

    test "at most max_visible blocks are visible" do
      layout =
        Enum.reduce(1..3, L.default(), fn _, acc ->
          {:ok, next, _id} = L.add_chart(acc, %{})
          next
        end)

      assert L.visible_count(layout) == L.max_visible()
      assert {:error, :limit} = L.add_chart(layout, %{})
    end

    test "chart blocks move among the visible blocks" do
      {:ok, layout, id} = L.add_chart(L.default(), %{})
      moved = L.move(layout, id, :up)
      assert Enum.find_index(moved, &(&1.id == id)) == length(L.blocks()) - 1
    end
  end
end
