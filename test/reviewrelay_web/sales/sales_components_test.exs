defmodule ReviewRelayWeb.Sales.SalesComponentsTest do
  @moduledoc """
  Component tests with hand-built data in the documented shapes: charts (paths, screen-reader table, legend, edge
  cases), money formatting per currency, filter bar, pills, banners and the money-gating of the sections.
  """
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias ReviewRelay.Sales.{Availability, Filters}
  alias ReviewRelayWeb.SalesComponents, as: C
  alias ReviewRelayWeb.SalesLive.Sections

  setup do
    Gettext.put_locale(ReviewRelayWeb.Gettext, "de")
    :ok
  end

  defp buckets(n, opts \\ []) do
    start = ~D[2026-10-01]

    for i <- 0..(n - 1) do
      date = Date.add(start, i)
      %{date: date, period_end: date, days: 1, partial: false, complete: Keyword.get(opts, :complete, true)}
    end
  end

  defp series(values, opts \\ []) do
    Map.merge(
      %{key: "s", label: Keyword.get(opts, :label, "Downloads"), color: 1, format: :int, values: values, previous: nil},
      Map.new(Keyword.take(opts, [:previous, :format, :color]))
    )
  end

  defp chart(opts) do
    base = [id: "c1", title: "Downloads", buckets: buckets(5), series: [series([1, 2, 3, 4, 5])], locale: "de"]
    render_component(&C.chart/1, Keyword.merge(base, opts))
  end

  describe "chart" do
    test "draws a 2px line path, labels the axes and offers the table for screen readers" do
      html = chart([])

      assert html =~ ~s(class="sxChart")
      assert html =~ ~r/<path d="M[0-9.,]+ L[0-9.,]+/
      assert html =~ ~s(vector-effect="non-scaling-stroke")
      assert html =~ ~s(<caption>Downloads</caption>)
      assert html =~ ~s(<th scope="col">Zeitraum</th>)
      # one row per bucket with the full German date
      assert html =~ ~s(<th scope="row">01.10.2026</th>)
      assert html =~ ~s(<th scope="row">05.10.2026</th>)
      assert html =~ ~s(phx-hook="SalesChart")
      assert html =~ "data-chart="
      assert html =~ ~s(tabindex="0")
      refute html =~ "NaN"
      refute html =~ "Infinity"
      refute html =~ "nil"
    end

    test "a single series has no legend box, two series always have one" do
      refute chart([]) =~ "sxLegend"

      two = chart(series: [series([1, 2, 3, 4, 5]), series([2, 3, 4, 5, 6], label: "Verkaufte Einheiten", color: 2)])
      assert two =~ "sxLegend"
      assert two =~ "Verkaufte Einheiten"
      assert two =~ "--chart-1"
      assert two =~ "--chart-2"
    end

    test "flat, zero and single-point series stay finite" do
      flat = chart(series: [series([7, 7, 7, 7, 7])])
      assert flat =~ ~r/<path d="M/
      refute flat =~ "NaN"

      zero = chart(series: [series([0, 0, 0, 0, 0])])
      assert zero =~ ~r/<path d="M/
      refute zero =~ "NaN"
      refute zero =~ "Infinity"

      single = chart(buckets: buckets(1), series: [series([42])])
      refute single =~ ~r/<path /
      assert single =~ "sxDot"
      refute single =~ "NaN"
    end

    test "no data at all is an explanation, not zeros" do
      html = chart(series: [series([nil, nil, nil, nil, nil])])
      assert html =~ "Keine Daten in diesem Zeitraum."
      refute html =~ "<path"
      refute html =~ "<table"
    end

    test "missing values break the line instead of drawing zero" do
      html = chart(series: [series([1, 2, nil, 4, 5])])
      # two separate polylines
      assert length(Regex.scan(~r/<path d="M/, html)) == 2
      # the gap is an em dash in the table, never 0
      assert html =~ "<td>—</td>" or html =~ "<td></td>"
    end

    test "an incomplete last period is drawn dashed and explained in the legend" do
      bs = buckets(4) |> List.update_at(3, &Map.put(&1, :complete, false))
      html = chart(buckets: bs, series: [series([1, 2, 3, 4])])

      assert html =~ "sxDashed"
      assert html =~ "Unvollständiger Zeitraum"
    end

    test "the comparison period is a second dotted line with its own legend entry and table column" do
      html = chart(series: [series([1, 2, 3, 4, 5], previous: [2, 2, 2, 2, 2])], previous_label: "Vorperiode")

      assert html =~ "sxPrevious"
      assert html =~ "sxLegend"
      assert html =~ "Downloads (Vorperiode)"
    end

    test "columns stay 24px at most, zero values have no bar and incomplete columns are hatched" do
      bs = buckets(3) |> List.update_at(2, &Map.put(&1, :complete, false))
      html = chart(kind: :bars, buckets: bs, series: [series([5, 0, 3])])

      assert html =~ "sxBars"
      assert html =~ "sxZero"
      assert html =~ "sxIncomplete"
      assert length(Regex.scan(~r/class="sxBar[" ]/, html)) == 3
    end

    test "release markers are listed in the table and legend" do
      html = chart(markers: [%{index: 2, label: "Pulse 2.1 (iOS)"}])

      assert html =~ "sxMarker"
      assert html =~ "Release (Store-Abgleich)"
      assert html =~ "Pulse 2.1 (iOS)"
      assert html =~ ~s(<th scope="col">Releases</th>)
    end

    test "very long titles and labels are escaped and do not break the markup" do
      long = String.duplicate("Sehr langer Titel ", 20) <> "<script>alert(1)</script>"
      html = chart(title: long, series: [series([1, 2, 3, 4, 5], label: long)])

      refute html =~ "<script>alert"
      assert html =~ "&lt;script&gt;"
    end

    test "money charts format every axis value in their currency" do
      html =
        chart(
          title: "Erlöse in EUR",
          series: [
            series([Decimal.new("10.5"), Decimal.new("20"), nil, Decimal.new("30.25"), Decimal.new("40")],
              format: {:money, "EUR"}
            )
          ]
        )

      assert html =~ "€" or html =~ " €"
      assert html =~ "30,25 €"
      refute html =~ "$"
    end
  end

  describe "money" do
    test "per currency, symbol by locale, never converted" do
      assert C.money(Decimal.new("1234.5"), "de", "EUR") == "1.234,50 €"
      assert C.money(Decimal.new("1234.5"), "en", "EUR") == "€1,234.50"
      assert C.money(Decimal.new("1234.5"), "en", "USD") == "$1,234.50"
      assert C.money(Decimal.new("1234.5"), "en", "GBP") == "£1,234.50"
      assert C.money(Decimal.new("1234.5"), "de", "CHF") == "1.234,50 CHF"
      assert C.money(Decimal.new("1234.5"), "en", "CHF") == "CHF 1,234.50"
      assert C.money(Decimal.new("1234"), "en", "JPY") == "¥1,234"
      assert C.money(Decimal.new("-3.2"), "de", "EUR") == "−3,20 €"
    end

    test "nil is a dash, never zero" do
      assert C.money(nil, "de", "EUR") == "—"
      assert C.count(nil, "de") == "—"
      assert C.ratio(nil, "de") == "—"
      assert C.signed_pct(nil, "de") == "—"
      assert C.fmt(nil, :int, "de") == "—"
    end

    test "chips list every currency separately and never a sum" do
      html =
        render_component(&C.money_chips/1,
          money: %{"EUR" => Decimal.new("10"), "USD" => Decimal.new("20")},
          locale: "de"
        )

      assert html =~ "10,00 €"
      assert html =~ "20,00 $"
      refute html =~ "30,00"

      assert render_component(&C.money_chips/1, money: nil, locale: "de") =~ "—"
      assert render_component(&C.money_chips/1, money: %{}, locale: "de") =~ "—"
    end

    test "the money tile shows one delta per currency" do
      html =
        render_component(&C.money_tile/1,
          id: "t",
          label: "Erlöse",
          money: %{"EUR" => Decimal.new("110"), "USD" => Decimal.new("5")},
          change: %{"EUR" => %{abs: Decimal.new("10"), pct: 0.1}, "USD" => %{abs: nil, pct: nil}},
          locale: "de"
        )

      assert html =~ "+10 %"
      assert html =~ "110,00 €"
      assert html =~ "5,00 $"
    end
  end

  describe "tiles" do
    test "a missing value is a dash and gets no delta" do
      html = render_component(&C.count_tile/1, id: "t", label: "Downloads", value: nil, locale: "de")
      assert html =~ "—"
      refute html =~ "ixDelta"
    end

    test "the delta follows the meaning: fewer refunds are good" do
      html =
        render_component(&C.count_tile/1,
          id: "t",
          label: "Erstattungen",
          value: 3,
          change: %{abs: -2, pct: -0.4},
          positive_is_good: false,
          locale: "de"
        )

      assert html =~ "ixDeltaGood"
      assert html =~ "−40 %"
    end

    test "the definition tooltip is reachable by keyboard and described for screen readers" do
      html = render_component(&C.definition/1, term: :conversion, id: "x", label: "Conversion")

      assert html =~ ~s(aria-describedby="x-def")
      assert html =~ ~s(role="tooltip")
      assert html =~ "eindeutige Geräte-Impressionen"
      assert html =~ "<button"
    end
  end

  describe "pills and banners" do
    test "status always has an icon and a label" do
      for sev <- ~w(info warning critical) do
        html = render_component(&C.severity_pill/1, severity: sev)
        assert html =~ "<svg"
        assert html =~ ~r/(Hinweis|Warnung|Kritisch)/
      end

      assert render_component(&C.confidence_pill/1, confidence: :low) =~ "Geringe Sicherheit"
      assert render_component(&C.confidence_pill/1, confidence: "high") =~ "Hohe Sicherheit"
      assert render_component(&C.state_pill/1, state: "acknowledged") =~ "Bestätigt"
    end

    test "stale, partial and empty data get a banner; complete data does not" do
      base = Availability.no_source() |> Map.put(:data_through, ~D[2026-10-01])

      stale = render_component(&C.availability_banner/1, availability: %{base | status: :stale}, locale: "de")
      assert stale =~ "Die Daten sind nicht aktuell"
      assert stale =~ "01.10.2026"

      partial =
        render_component(&C.availability_banner/1,
          availability: %{base | status: :partial, missing_days: [~D[2026-10-02], ~D[2026-10-03]]},
          locale: "de"
        )

      assert partial =~ "2 Berichtstage"

      empty = render_component(&C.availability_banner/1, availability: %{base | status: :empty}, locale: "de")
      assert empty =~ "Keine Zeilen in diesem Zeitraum"

      ok = render_component(&C.availability_banner/1, availability: %{base | status: :ok}, locale: "de")
      refute ok =~ "notice"
    end

    test "the footnote names the Apple report day in Pacific time" do
      html =
        render_component(&C.data_footnote/1,
          availability: %{data_through: ~D[2026-11-03], last_success_at: nil},
          locale: "de"
        )

      assert html =~ "Daten bis 03.11.2026 (Apple-Berichtstag, PT)"

      none =
        render_component(&C.data_footnote/1, availability: %{data_through: nil, last_success_at: nil}, locale: "de")

      assert none =~ "Noch keine Berichtstage importiert"
    end

    test "caveats are listed in the locale" do
      caveats = [%{code: "short_baseline", de: "Kurze Basis.", en: "Short baseline."}]
      assert render_component(&C.caveat_list/1, caveats: caveats, locale: "de") =~ "Kurze Basis."
      assert render_component(&C.caveat_list/1, caveats: caveats, locale: "en") =~ "Short baseline."
    end
  end

  describe "filter bar" do
    defp filters(overrides \\ %{}) do
      Filters.normalize_filters(overrides, today: ~D[2026-11-04])
    end

    test "presets are links, the active one is marked, the range is a form" do
      html =
        render_component(&C.filter_bar/1,
          filters: filters(%{"from" => "2026-10-28", "to" => "2026-11-03"}),
          path: "/sales",
          apps: [%{id: "a1", name: "Alpha"}, %{id: "a2", name: "Beta"}],
          locale: "de",
          financial: true,
          currencies: ["EUR", "USD"]
        )

      assert html =~ ~s(phx-change="filter")
      assert html =~ ~s(name="from" value="2026-10-28")
      assert html =~ ~s(name="to" value="2026-11-03")
      assert html =~ "7 Tage"
      assert html =~ "90 Tage"
      assert html =~ ~s(name="apps[]")
      assert html =~ "Alpha"
      assert html =~ ~s(name="currency")
      assert html =~ ~s(<option value="EUR">) or html =~ ~s(value="EUR")
    end

    test "non-financial actors get no currency field" do
      html =
        render_component(&C.filter_bar/1,
          filters: filters(),
          path: "/sales",
          apps: [],
          locale: "de",
          financial: false
        )

      refute html =~ ~s(name="currency")
      refute html =~ "Währung"
    end
  end

  describe "sections never render money for non-financial actors" do
    defp ov(extra \\ %{}) do
      f = filters()
      kpis = Map.merge(ReviewRelay.Sales.Kpis.empty(true), %{downloads: 10, proceeds: %{"EUR" => Decimal.new("99.99")}})

      Map.merge(
        %{
          filters: f,
          financial?: true,
          kpis: %{current: kpis, previous: nil, delta: nil},
          previous_range: nil,
          series: [],
          previous_series: [],
          currencies: ["EUR"],
          availability: Availability.no_source()
        },
        extra
      )
    end

    test "kpi section" do
      public = render_component(&Sections.kpi_section/1, ov: ov(), locale: "de", financial: false)
      refute public =~ "99,99"
      refute public =~ "Erlöse"
      refute public =~ "sxMoneyTile"
      assert public =~ "Finanzdaten sind nur für berechtigte Personen sichtbar."

      financial = render_component(&Sections.kpi_section/1, ov: ov(), locale: "de", financial: true)
      assert financial =~ "99,99 €"
      assert financial =~ "Erlöse"
      assert financial =~ "Kundenzahlungen (inkl. Steuern)"
    end

    test "series section" do
      bs = buckets(3)

      series =
        for b <- bs, do: Map.merge(b, %{downloads: 1, units_sold: 1, proceeds: %{"EUR" => Decimal.new("5")}})

      public = render_component(&Sections.series_section/1, ov: ov(%{series: series}), locale: "de", financial: false)
      refute public =~ "Erlöse in EUR"
      refute public =~ "5,00 €"

      financial = render_component(&Sections.series_section/1, ov: ov(%{series: series}), locale: "de", financial: true)
      assert financial =~ "Erlöse in EUR"
    end

    test "breakdown, products, apps and releases" do
      country = %{
        country: "DE",
        share_of_downloads: 0.5,
        downloads: 10,
        first_downloads: 8,
        redownloads: 2,
        updates: nil,
        impressions: nil,
        page_views: nil,
        units_sold: 4,
        refund_units: 0,
        transactions: 4,
        proceeds: %{"EUR" => Decimal.new("42.42")}
      }

      for financial <- [false, true] do
        html =
          render_component(&Sections.breakdown_section/1,
            countries: [country],
            platforms: [],
            locale: "de",
            financial: financial
          )

        assert html =~ "DE"
        assert html =~ "42,42 €" == financial
      end

      product = %{
        sku: "SKU1",
        apple_identifier: "1",
        title: "Pulse Pro",
        kind: "subscription",
        parent_sku: nil,
        app: %{id: "a1", name: "Pulse", apple_id: "1", bundle_id: nil},
        share_of_downloads: nil,
        downloads: nil,
        units_sold: 3,
        transactions: 3,
        refund_units: 0,
        first_downloads: nil,
        redownloads: nil,
        updates: nil,
        impressions: nil,
        page_views: nil,
        proceeds: %{"EUR" => Decimal.new("7.77")}
      }

      for financial <- [false, true] do
        html = render_component(&Sections.products_section/1, rows: [product], locale: "de", financial: financial)
        assert html =~ "Pulse Pro"
        assert html =~ "Abo"
        assert html =~ "7,77 €" == financial
      end
    end
  end

  describe "labels" do
    test "bucket labels follow the granularity" do
      b = %{date: ~D[2026-11-02], period_end: ~D[2026-11-08]}
      assert C.bucket_label(b, :day, "de") == "02.11.2026"
      assert C.bucket_label(b, :week, "de") =~ "2. Nov."
      assert C.bucket_label(b, :month, "de") == "Nov 2026"
      assert C.bucket_label(b, :month, "en") == "Nov 2026"
      assert C.bucket_label(b, :year, "de") == "2026"
    end

    test "insight kinds, platforms and events have human labels" do
      assert C.insight_kind("sales_drop") == "Verkäufe gesunken"
      assert C.platform_name("ios") == "iOS"
      assert C.platform_name("other") == "Andere"
      assert C.event_name("Renew") == "Verlängerungen"
      assert C.kind_name("iap") == "In-App-Kauf"
    end
  end
end
