defmodule ReviewRelayWeb.Sales.ArrangeTest do
  @moduledoc "Order and top-n limit of the apps and products blocks (`Sections.arrange_apps/4`, `arrange_products/4`)."
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias ReviewRelayWeb.SalesLive.Sections

  defp app(name, downloads, opts \\ []) do
    %{
      app: %{id: name, name: name},
      kpis: %{downloads: downloads, installs: nil, revenue: opts[:revenue], units_sold: 0},
      delta: opts[:delta] && %{downloads: %{abs: 1, pct: opts[:delta]}},
      stores: ["apple"],
      platforms: opts[:platforms] || [],
      sparkline: [],
      sparklines: %{},
      availability: %{}
    }
  end

  test "apps by downloads, revenue in one currency, change and name; top-n reports what is left out" do
    rows = [
      app("b", 5, revenue: %{"EUR" => Decimal.new("9")}, delta: 0.5),
      app("a", 50, revenue: %{"EUR" => Decimal.new("1"), "USD" => Decimal.new("100")}, delta: -0.1),
      app("c", nil, delta: nil)
    ]

    names = fn {list, left} -> {Enum.map(list, & &1.app.name), left} end

    assert names.(Sections.arrange_apps(rows, "downloads", 0)) == {["a", "b", "c"], 0}
    # the revenue order uses one currency (the one most apps have, here EUR) and never adds currencies
    assert names.(Sections.arrange_apps(rows, "revenue", 0)) == {["b", "a", "c"], 0}
    assert names.(Sections.arrange_apps(rows, "revenue", 0, "USD")) == {["a", "b", "c"], 0}
    assert names.(Sections.arrange_apps(rows, "change", 0)) == {["b", "a", "c"], 0}
    assert names.(Sections.arrange_apps(rows, "name", 2)) == {["a", "b"], 1}
  end

  test "products by units, name and the default order with a limit" do
    rows = for {sku, units} <- [{"x", 1}, {"y", 9}, {"z", 4}], do: %{sku: sku, title: nil, units_sold: units}
    skus = fn {list, left} -> {Enum.map(list, & &1.sku), left} end

    assert skus.(Sections.arrange_products(rows, "units", 2)) == {["y", "z"], 1}
    assert skus.(Sections.arrange_products(rows, "name", 50)) == {["x", "y", "z"], 0}
    assert skus.(Sections.arrange_products(rows, "downloads", 50)) == {["x", "y", "z"], 0}
  end

  test "the apps block renders a table with platforms and says how many apps are left out" do
    rows = [app("Alpha", 9, platforms: ["ios", "macos"]), app("Beta", 3), app("Gamma", 1)]

    html =
      render_component(&Sections.apps_section/1,
        rows: rows,
        locale: "de",
        financial: false,
        view: "table",
        sort: "downloads",
        top: 2
      )

    assert html =~ ~s(data-apps-view="table")
    assert html =~ ~s(data-platform="ios")
    assert html =~ ~s(data-platform="macos")
    refute html =~ "Gamma"
    assert html =~ "1 weitere App wird nicht angezeigt."
  end
end
