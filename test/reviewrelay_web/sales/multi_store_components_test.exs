defmodule ReviewRelayWeb.Sales.MultiStoreComponentsTest do
  @moduledoc """
  The store-aware building blocks with hand-built data: badges and the two chart colours, store chips, per-store
  banners and footnotes, the side-by-side cards (unknown proceeds are shown as such, money only for financial actors),
  the Google install section with its empty and partial states, one-store workspaces staying as they were.
  """
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias ReviewRelay.Sales.{Availability, Filters, Kpis}
  alias ReviewRelayWeb.SalesComponents, as: C
  alias ReviewRelayWeb.SalesLive.Sections

  setup do
    Gettext.put_locale(ReviewRelayWeb.Gettext, "de")
    :ok
  end

  defp filters(overrides \\ %{}), do: Filters.normalize_filters(overrides, today: ~D[2026-11-04])

  defp kpis(extra, financial? \\ true), do: Map.merge(Kpis.empty(financial?), Map.new(extra))

  defp avail(status, extra \\ %{}) do
    Map.merge(
      %{Availability.no_source() | status: status, data_through: ~D[2026-11-01], source_count: 1},
      Map.new(extra)
    )
  end

  defp usd(value), do: %{"USD" => Decimal.new(value)}

  defp store_row(store, kpi_extra, opts \\ []) do
    base = %{
      store: store,
      present?: true,
      kpis: kpis(kpi_extra, Keyword.get(opts, :financial, true)),
      previous: nil,
      delta: nil,
      sales: %{
        paid_app_units: 5,
        iap_units: 7,
        subscription_units: 3,
        subscriptions_new: 2,
        subscriptions_renew: 1,
        units_sold: 15,
        refund_units: 1,
        transactions: 16
      },
      availability: Keyword.get(opts, :availability, avail(:ok))
    }

    if Keyword.get(opts, :financial, true),
      do:
        Map.merge(base, %{
          customer_billing: usd("12.50"),
          proceeds: if(store == "apple", do: usd("8.00")),
          earnings:
            if(store == "google_play",
              do: %{"EUR" => %{"Charge" => Decimal.new("10.00"), "Google fee" => Decimal.new("-1.50")}}
            )
        }),
      else: base
  end

  describe "badge and colours" do
    test "the store is named and carries its stable chart colour" do
      apple = render_component(&C.store_badge/1, store: "apple")
      google = render_component(&C.store_badge/1, store: "google_play")

      assert apple =~ "App Store" and apple =~ "--chart-1"
      assert google =~ "Google Play" and google =~ "--chart-3"
      assert C.store_color("apple") != C.store_color("google_play")
      assert C.combined_color() not in [C.store_color("apple"), C.store_color("google_play")]
    end

    test "a chart with one series per store keeps the store colours in line and legend" do
      buckets =
        for i <- 0..4,
            do: %{
              date: Date.add(~D[2026-10-01], i),
              period_end: Date.add(~D[2026-10-01], i),
              days: 1,
              partial: false,
              complete: true
            }

      html =
        render_component(&C.chart/1,
          id: "c",
          title: "Downloads, Installationen",
          locale: "de",
          buckets: buckets,
          series: [
            %{
              key: "d",
              label: "Downloads (App Store)",
              color: C.store_color("apple"),
              format: :int,
              values: [1, 2, 3, 4, 5]
            },
            %{
              key: "i",
              label: "Installationen (Google Play)",
              color: C.store_color("google_play"),
              format: :int,
              values: [5, 4, 3, 2, 1]
            }
          ]
        )

      assert html =~ "Downloads (App Store)" and html =~ "Installationen (Google Play)"
      assert html =~ "--sx-c: var(--chart-1)" and html =~ "--sx-c: var(--chart-3)"
      # both labels are in the screen-reader table, so colour is never the only carrier of meaning
      assert html =~ ~s|<th scope="col">Installationen (Google Play)</th>|
    end
  end

  describe "filter bar" do
    defp bar(f, stores), do: render_component(&C.filter_bar/1, filters: f, path: "/sales", locale: "de", stores: stores)

    test "two stores: All / App Store / Google Play as radios, the active one checked" do
      html = bar(filters(%{"store" => "google_play"}), ["apple", "google_play"])

      assert html =~ ~s(name="store")
      assert html =~ "Alle Stores"
      assert html =~ "App Store" and html =~ "Google Play"
      assert html =~ ~r/<input type="radio" name="store" value="google_play" checked/
      refute html =~ ~r/<input type="radio" name="store" value="apple" checked/
      assert html =~ "android"
    end

    test "one store: no chips, unless a store filter is active" do
      refute bar(filters(), ["apple"]) =~ ~s(name="store")
      refute bar(filters(), []) =~ ~s(name="store")
      assert bar(filters(%{"store" => "apple"}), ["apple"]) =~ ~s(name="store")
    end
  end

  describe "banners and footnote" do
    test "a lagging store gets its own line; the combined note explains the common days" do
      availability =
        avail(:partial, %{
          missing_days: [~D[2026-11-02]],
          stores: %{
            "apple" => avail(:ok, %{data_through: ~D[2026-11-03]}),
            "google_play" => avail(:stale, %{data_through: ~D[2026-10-31]})
          }
        })

      html = render_component(&C.availability_banner/1, availability: availability, locale: "de")

      assert html =~ ~s(data-store-banner="google_play")
      refute html =~ ~s(data-store-banner="apple")
      assert html =~ "Daten nur bis 31.10.2026"
      assert html =~ "nur für Tage vollständig, die jeder Store importiert hat"
    end

    test "Google only: the stale banner talks about the monthly file, not about Apple" do
      availability = avail(:stale, %{stores: %{"google_play" => avail(:stale)}})
      html = render_component(&C.availability_banner/1, availability: availability, locale: "de")
      assert html =~ "Google-Play-Tag"
      assert html =~ "Monatsberichte"
      refute html =~ "Apple-Berichtstag"
    end

    test "the footnote names the day semantics of each store" do
      availability =
        avail(:ok, %{
          stores: %{
            "apple" => avail(:ok, %{data_through: ~D[2026-11-03]}),
            "google_play" => avail(:ok, %{data_through: ~D[2026-11-02]})
          }
        })

      html =
        String.replace(render_component(&C.data_footnote/1, availability: availability, locale: "de"), ~r/\s+/, " ")

      assert html =~ "App Store: Daten bis 03.11.2026"
      assert html =~ "Berichtstage in Pacific Time"
      assert html =~ "Google Play: Daten bis 02.11.2026"
      assert html =~ "UTC-Bestelltage der Monatsdatei"
    end
  end

  describe "side-by-side cards" do
    defp cards(by_store, opts \\ []) do
      render_component(&Sections.stores_section/1,
        by_store: by_store,
        ov: %{},
        locale: Keyword.get(opts, :locale, "de"),
        financial: Keyword.get(opts, :financial, true)
      )
    end

    test "downloads belong to the App Store, installs to Google Play; proceeds are unknown for Google" do
      html =
        cards([
          store_row("apple", downloads: 100, first_downloads: 80, redownloads: 20),
          store_row("google_play", installs: 250, uninstalls: 40, device_installs: 300)
        ])

      assert html =~ ~s(data-store-card="apple")
      assert html =~ ~s(data-store-card="google_play")
      assert html =~ "Installationen (Nutzer)"
      assert html =~ "Von Google Play nicht gemeldet (unbekannt, nicht 0)"
      assert html =~ "Zeilen des Earnings-Berichts im Zeitraum"
      assert html =~ "Google fee"
      assert html =~ "Vorzeichen wie im Bericht; es wird kein Nettobetrag berechnet."
      assert html =~ "nicht addiert"
      refute html =~ ">0<"
    end

    test "English" do
      html = cards([store_row("google_play", installs: 250), store_row("apple", downloads: 1)], locale: "en")
      Gettext.put_locale(ReviewRelayWeb.Gettext, "en")
      html_en = cards([store_row("google_play", installs: 250), store_row("apple", downloads: 1)], locale: "en")

      assert html =~ "Google Play"
      assert html_en =~ "Not reported by Google Play (unknown, not 0)"
      assert html_en =~ "App Store and Google Play side by side"
    end

    test "non-financial actors get the counts and no money block at all" do
      html =
        cards(
          [
            store_row("apple", [downloads: 100], financial: false),
            store_row("google_play", [installs: 250], financial: false)
          ],
          financial: false
        )

      assert html =~ "250"
      for text <- ["USD", "Earnings", "Erlöse", "Google fee", "Kundenzahlungen (inkl."], do: refute(html =~ text, text)
    end

    test "missing data is a dash and an availability note, never zero" do
      empty =
        store_row("google_play", [],
          availability: avail(:empty, %{note: %{de: "Noch keine Dateien.", en: "No files yet."}})
        )

      empty = %{empty | sales: Map.new(empty.sales, fn {k, _} -> {k, nil} end)}
      html = cards([store_row("apple", downloads: 3), empty])

      assert html =~ "Noch keine Dateien."
      assert html =~ "—"
    end

    test "an App Store only workspace renders nothing (unchanged pages)" do
      assert cards([store_row("apple", downloads: 3)]) =~ ~r/\A\s*\z/
    end
  end

  describe "KPI tiles" do
    defp ov(stores, current) do
      %{
        filters: filters(),
        kpis: %{current: current, previous: nil, delta: nil},
        stores:
          Enum.map(
            stores,
            &%{store: &1, kpis: %{current: current, previous: nil, delta: nil}, availability: avail(:ok)}
          ),
        comparison: %{through: nil, stores: stores},
        previous_range: nil,
        availability:
          avail(:ok, %{measures: %{sales: true, analytics: true, installs: true, subscriptions: false, finance: true}}),
        series: [],
        previous_series: [],
        currencies: []
      }
    end

    defp tiles(stores, current, financial \\ true) do
      render_component(&Sections.kpi_section/1, ov: ov(stores, current), locale: "de", financial: financial)
    end

    test "both stores: downloads and installs as separate tiles with their store in the label" do
      html =
        tiles(
          ["apple", "google_play"],
          kpis(
            downloads: 10,
            first_downloads: 8,
            redownloads: 2,
            installs: 99,
            uninstalls: 5,
            units_sold: 4,
            refund_units: 0,
            transactions: 4,
            revenue: usd("5.00"),
            proceeds: usd("3.00")
          )
        )

      assert html =~ "Downloads (App Store)"
      assert html =~ "Installationen (Google Play)"
      assert html =~ "Verkaufte Einheiten (alle Stores)"
      assert html =~ "Erlöse (App Store)"
      assert html =~ "Google Play meldet keinen Erlös je Verkauf"
      assert html =~ "Kundenzahlungen, alle Stores (inkl. Steuern)"
      assert html =~ ~s(id="kpi-installs")
    end

    test "Google only: no download, impression or proceeds tiles" do
      html =
        tiles(
          ["google_play"],
          kpis(installs: 99, uninstalls: 5, units_sold: 4, refund_units: 0, transactions: 4, revenue: usd("5.00"))
        )

      assert html =~ ~s(id="kpi-installs")
      refute html =~ ~s(id="kpi-downloads")
      refute html =~ ~s(id="kpi-impressions")
      refute html =~ ~s(id="kpi-proceeds")
      assert html =~ ~s(id="kpi-revenue")
    end

    test "App Store only keeps the old tiles and labels" do
      html =
        tiles(
          ["apple"],
          kpis(
            downloads: 10,
            first_downloads: 8,
            redownloads: 2,
            units_sold: 4,
            refund_units: 0,
            transactions: 4,
            revenue: usd("5.00"),
            proceeds: usd("3.00")
          )
        )

      assert html =~ ~s(id="kpi-downloads")
      refute html =~ ~s(id="kpi-installs")
      refute html =~ "Downloads (App Store)"
      assert html =~ "Kundenzahlungen (inkl. Steuern)"
    end

    test "the comparison note names the last common day" do
      view = ov(["apple", "google_play"], kpis(installs: 1))

      html =
        render_component(&Sections.kpi_section/1,
          ov: %{view | comparison: %{through: ~D[2026-10-31], stores: ["apple", "google_play"]}},
          locale: "de",
          financial: true
        )

      assert html =~ "bis zum 31.10.2026"
    end

    test "non-financial: counts of both stores, no money tile" do
      html =
        tiles(
          ["apple", "google_play"],
          kpis(
            [
              downloads: 10,
              first_downloads: 8,
              redownloads: 2,
              installs: 99,
              uninstalls: 5,
              units_sold: 4,
              refund_units: 0,
              transactions: 4
            ],
            false
          ),
          false
        )

      assert html =~ ~s(id="kpi-installs")
      refute html =~ ~s(id="kpi-revenue")
      refute html =~ ~s(id="kpi-proceeds")
    end
  end

  describe "app cards" do
    test "an app in both stores shows both measures and badges; an Apple-only app is unchanged" do
      both = %{
        app: %{id: "a1", name: "Duo"},
        stores: ["apple", "google_play"],
        kpis: kpis(downloads: 10, installs: 40, units_sold: 3),
        delta: nil,
        by_store: %{},
        sparkline: [1, 2],
        sparklines: %{"apple" => [1, 2], "google_play" => [3, 4]},
        availability: avail(:ok)
      }

      apple = %{both | app: %{id: "a2", name: "Solo"}, stores: ["apple"], kpis: kpis(downloads: 10, units_sold: 3)}

      html = render_component(&Sections.apps_section/1, rows: [both, apple], locale: "de", financial: true)

      assert html =~ "Downloads (App Store)"
      assert html =~ "Installationen (Google Play)"
      assert [duo, solo] = String.split(html, ~s(data-app-card="a2"))
      assert duo =~ "sxStoreBadge"
      refute solo =~ "sxStoreBadge"
      refute solo =~ "Installationen"
    end
  end

  describe "Google install section" do
    defp google_funnel(extra \\ %{}) do
      google =
        Map.merge(
          %{
            installs: 120,
            uninstalls: 30,
            device_installs: 150,
            device_uninstalls: 35,
            device_updates: 400,
            previous: nil,
            delta: nil,
            impressions: nil,
            page_views: nil,
            active_devices: %{count: 5000, as_of: ~D[2026-11-03], snapshot_dates: [~D[2026-11-03]]},
            series: [
              %{
                date: ~D[2026-11-03],
                period_end: ~D[2026-11-03],
                days: 1,
                partial: false,
                complete: true,
                installs: 120,
                uninstalls: 30,
                device_installs: 150,
                device_uninstalls: 35,
                device_updates: 400
              }
            ],
            by_country: [
              %{
                country: "DE",
                installs: 80,
                uninstalls: 20,
                device_installs: 100,
                device_uninstalls: 25,
                device_updates: 300
              }
            ],
            availability: avail(:ok),
            note: %{de: "Google nennt tägliche Nutzer-Installationen.", en: "Google reports daily user installs."}
          },
          extra
        )

      %{filters: filters(), stores: ["apple", "google_play"], google: google}
    end

    test "installs, the snapshot as of its day, and what Google does not report" do
      html = render_component(&Sections.google_installs_section/1, funnel: google_funnel(), locale: "de")

      assert html =~ "Installationen (Nutzer)"
      assert html =~ "Aktive Geräte (Momentaufnahme)"
      assert html =~ "Stand 03.11.2026"
      assert html =~ "In diesen Dateien von Google nicht gemeldet"
      assert html =~ "Google nennt tägliche Nutzer-Installationen."
      assert html =~ ~s(id="gp-installs-chart")
      assert html =~ "Installationen nach Land (Google Play)"
    end

    test "snapshots of different days are not added up" do
      funnel =
        google_funnel(%{
          active_devices: %{count: nil, as_of: ~D[2026-11-03], snapshot_dates: [~D[2026-11-02], ~D[2026-11-03]]}
        })

      html = render_component(&Sections.google_installs_section/1, funnel: funnel, locale: "de")
      assert html =~ "Momentaufnahmen verschiedener Tage: nicht addiert"
    end

    test "no install data: an explanation instead of zeros" do
      funnel =
        google_funnel(%{
          installs: nil,
          uninstalls: nil,
          device_installs: nil,
          series: [],
          by_country: [],
          active_devices: nil,
          availability:
            avail(:empty, %{
              note: %{de: "Noch keine Installationsdaten im Zeitraum.", en: "No install data in this period yet."}
            })
        })

      html = render_component(&Sections.google_installs_section/1, funnel: funnel, locale: "de")
      assert html =~ "Keine Installationsstatistik"
      assert html =~ "Noch keine Installationsdaten im Zeitraum."
      refute html =~ ~s(id="gp-installs")
    end

    test "nothing without a Google store" do
      assert render_component(&Sections.google_installs_section/1,
               funnel: %{google_funnel() | google: nil},
               locale: "de"
             ) =~
               ~r/\A\s*\z/
    end
  end

  describe "releases, definitions" do
    test "a Google release names its store and its primary measure" do
      impact = %{
        release: %{version: "2.0", platform: "ANDROID", released_at: ~U[2026-10-10 12:00:00Z], source: "google_play"},
        store: "google_play",
        primary_metric: :installs,
        app_id: "a1",
        release_day: ~D[2026-10-10],
        before: kpis(installs: 100, units_sold: 5, transactions: 5),
        after: kpis(installs: 140, units_sold: 6, transactions: 6),
        delta:
          Kpis.delta(
            kpis(installs: 140, units_sold: 6, transactions: 6),
            kpis(installs: 100, units_sold: 5, transactions: 5)
          ),
        reviews: %{before: %{count: 1, avg_rating: 4.0, negative: 0}, after: %{count: 1, avg_rating: 3.0, negative: 1}},
        ranges: %{before: {~D[2026-09-26], ~D[2026-10-09]}, after: {~D[2026-10-11], ~D[2026-10-24]}},
        window_days: 14,
        confidence: :medium,
        z: 2.0,
        caveats: []
      }

      html = render_component(&Sections.releases_section/1, impacts: [impact], locale: "de", financial: true)
      assert html =~ ~s(data-store="google_play")
      assert html =~ "Installationen (Nutzer, Google Play)"
      assert html =~ "+40"
    end

    test "Google terms are only defined where Google data exists" do
      with_google = render_component(&Sections.definitions/1, financial: true, stores: ["apple", "google_play"])
      without = render_component(&Sections.definitions/1, financial: true, stores: ["apple"])

      assert with_google =~ "Installationen (Google Play): tägliche Nutzer-Installationen"
      assert with_google =~ "Momentaufnahme"
      assert with_google =~ "UTC"
      refute without =~ "Installationen (Google Play)"
      refute without =~ "Momentaufnahme"
    end

    test "the Google definition of customer billing is only shown to financial readers" do
      assert render_component(&Sections.definitions/1, financial: true, stores: ["google_play"]) =~ "Entwicklererlös"
      refute render_component(&Sections.definitions/1, financial: false, stores: ["google_play"]) =~ "Entwicklererlös"
    end
  end
end
