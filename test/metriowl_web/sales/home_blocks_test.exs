defmodule MetriOwlWeb.Sales.HomeBlocksTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest, only: [render_component: 2]

  alias MetriOwlWeb.SalesLive.HomeBlocks

  defp render(locale, today) do
    Gettext.put_locale(MetriOwlWeb.Gettext, locale)

    summary = %{
      last_day: ~D[2026-11-29],
      amounts: "converted",
      currency: nil,
      tiles: [%{key: "day", from: ~D[2026-11-29], to: ~D[2026-11-29], earnings: %{}, refunds: %{}, previous: nil}],
      spark: [],
      leftover: nil
    }

    render_component(&HomeBlocks.earnings/1, summary: summary, today: today, locale: locale)
  end

  test "the day tile says yesterday only for the viewer's yesterday" do
    assert render("de", ~D[2026-11-30]) =~ "Gestern (29. Nov.)"
    assert render("en", ~D[2026-11-30]) =~ "Yesterday (Nov 29)"
  end

  test "an older report day is named as the last report day" do
    html = render("de", ~D[2026-12-01])
    assert html =~ "Letzter Berichtstag (29. Nov.)"
    refute html =~ "Gestern"

    assert render("en", ~D[2026-12-01]) =~ "Last report day (Nov 29)"
  end

  test "top apps name the app in a visible label (not the hidden chart bar label)" do
    top = %{
      currency: "USD",
      from: ~D[2026-11-01],
      to: ~D[2026-11-29],
      rows: [%{app_id: "app1", name: "Alpha App", earnings: Decimal.new(10), share: 1.0}]
    }

    html = render_component(&HomeBlocks.top_apps/1, top: top, locale: "de")

    assert html =~ ~r/class="sxBarName"[^>]*>Alpha App</
    refute html =~ "sxBarLabel"
  end
end
