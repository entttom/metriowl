defmodule ReviewRelayWeb.Sales.SectionsTest do
  @moduledoc """
  The page sections rendered from hand-built maps in the documented shapes (`Sales.Metrics`, `Combined`,
  `ReleaseImpact`, `Reports`, `Insights`): figures, deltas, per-currency money, caveats, definitions and the
  withheld-data explanation. The domain stubs return empty results, so this is where the data paths are exercised.
  """
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias ReviewRelay.Sales.{Availability, Filters, Kpis}
  alias ReviewRelayWeb.SalesLive.{Insights, Payouts, Reports, Sections}

  setup do
    Gettext.put_locale(ReviewRelayWeb.Gettext, "de")
    :ok
  end

  @filters Filters.normalize_filters(%{"from" => "2026-10-01", "to" => "2026-10-03"}, today: ~D[2026-11-04])

  defp avail(overrides \\ %{}) do
    Map.merge(
      %{
        Availability.no_source()
        | status: :ok,
          data_through: ~D[2026-10-03],
          last_success_at: ~U[2026-11-04 08:00:00Z],
          source_count: 1,
          note: nil,
          measures: %{sales: true, analytics: false, subscriptions: true, finance: true}
      },
      overrides
    )
  end

  defp bucket(date, extra) do
    Map.merge(
      %{date: date, period_end: date, days: 1, partial: false, complete: true},
      Map.merge(Map.new(Kpis.count_keys(), &{&1, nil}), extra)
    )
  end

  defp ov(financial?) do
    current = %{
      Kpis.empty(financial?)
      | downloads: 1250,
        first_downloads: 1000,
        redownloads: 250,
        units_sold: 80,
        refund_units: 3,
        transactions: 90
    }

    current =
      if financial?,
        do: %{
          current
          | proceeds: %{"EUR" => Decimal.new("123.45"), "USD" => Decimal.new("10")},
            revenue: %{"EUR" => Decimal.new("160")}
        },
        else: current

    series =
      for {d, n} <- Enum.with_index([~D[2026-10-01], ~D[2026-10-02], ~D[2026-10-03]]) do
        extra = %{downloads: 100 * (n + 1), units_sold: 10 * (n + 1)}
        bucket(d, if(financial?, do: Map.put(extra, :proceeds, %{"EUR" => Decimal.new(n + 1)}), else: extra))
      end

    delta = %{
      downloads: %{abs: 250, pct: 0.25},
      units_sold: %{abs: -10, pct: -0.11},
      refund_units: %{abs: 1, pct: 0.5},
      proceeds: %{"EUR" => %{abs: Decimal.new("23"), pct: 0.23}, "USD" => %{abs: nil, pct: nil}}
    }

    %{
      filters: @filters,
      financial?: financial?,
      kpis: %{current: current, previous: current, delta: delta},
      previous_range: {~D[2026-09-28], ~D[2026-09-30]},
      series: series,
      previous_series: series,
      currencies: if(financial?, do: ["EUR", "USD"], else: []),
      availability: avail()
    }
  end

  test "KPIs: counts, deltas against the comparison range, definitions, honest dashes" do
    html = render_component(&Sections.kpi_section/1, ov: ov(false), locale: "de", financial: false)

    assert html =~ "1.250"
    assert html =~ "Erstdownloads 1.000 · Re-Downloads 250"
    assert html =~ "+25 %"
    assert html =~ "−11 %"
    assert html =~ "ggü. 28.09.2026 – 30.09.2026"
    # analytics reports are not there: impressions are a dash and the tile says why
    assert html =~ "Analytics-Berichte noch nicht verfügbar"
    assert html =~ "Impressionen"
    assert html =~ ~s(role="tooltip")
    refute html =~ "123,45"
    refute html =~ "Kundenzahlungen (inkl. Steuern)"
  end

  test "KPIs for financial actors: every currency has its own row and delta" do
    html = render_component(&Sections.kpi_section/1, ov: ov(true), locale: "de", financial: true)

    assert html =~ "123,45 €"
    assert html =~ "10,00 $"
    assert html =~ "+23 %"
    assert html =~ "Kundenzahlungen (inkl. Steuern)"
    assert html =~ "160,00 €"
    refute html =~ "133,45"
  end

  test "without a comparison there is no delta and no comparison label" do
    base = ov(false)

    html =
      render_component(&Sections.kpi_section/1,
        ov: %{base | kpis: %{base.kpis | previous: nil, delta: nil}},
        locale: "de",
        financial: false
      )

    refute html =~ "ixDelta"
    refute html =~ "ggü. "
  end

  test "series section: legend, previous period, proceeds charts per currency only for financial actors" do
    public = render_component(&Sections.series_section/1, ov: ov(false), locale: "de", financial: false)
    assert public =~ "Downloads und verkaufte Einheiten"
    assert public =~ "Vergleichszeitraum"
    refute public =~ "Erlöse in"

    financial = render_component(&Sections.series_section/1, ov: ov(true), locale: "de", financial: true)
    assert financial =~ "Erlöse in EUR"
    assert financial =~ "Erlöse in USD"
    # a currency without sales in a bucket that has money data is a real zero
    assert financial =~ "0,00 $"
  end

  test "apps section: cards with sparkline, change and the access-restricted money" do
    rows = [
      %{
        app: %{id: "a1", name: "Pulse", apple_id: "1", bundle_id: nil},
        kpis: %{Kpis.empty(true) | downloads: 40, units_sold: 3, proceeds: %{"EUR" => Decimal.new("9.5")}},
        delta: %{downloads: %{abs: 5, pct: 0.14}},
        sparkline_metric: :downloads,
        sparkline: [1, 2, nil, 5],
        availability: avail()
      },
      %{
        app: %{id: "a2", name: "Leer", apple_id: nil, bundle_id: nil},
        kpis: Kpis.empty(true),
        delta: nil,
        sparkline_metric: :downloads,
        sparkline: [],
        availability: avail(%{status: :empty})
      }
    ]

    html = render_component(&Sections.apps_section/1, rows: rows, locale: "de", financial: true)
    assert html =~ ~s(href="/sales/apps/a1")
    assert html =~ "+14 %"
    assert html =~ "9,50 €"
    assert html =~ "Keine Verkaufszeilen in diesem Zeitraum."
    assert html =~ ~s(role="img")

    public = render_component(&Sections.apps_section/1, rows: rows, locale: "de", financial: false)
    refute public =~ "9,50 €"
    refute public =~ "Erlöse"
  end

  test "funnel: steps, exact formulas, Apple's definition and the withheld-data note" do
    funnel = %{
      filters: @filters,
      impressions: 10_000,
      page_views: 2_000,
      first_downloads: 300,
      redownloads: 40,
      downloads: 340,
      conversion: %{
        view_rate: 0.2,
        download_rate: 0.15,
        formulas: ReviewRelay.Sales.Metrics.formulas(),
        previous: %{view_rate: 0.18, download_rate: nil},
        note: %{de: "Nur Zählungen.", en: "Counts only."}
      },
      series: [
        Map.merge(bucket(~D[2026-10-01], %{}), %{
          impressions: 3000,
          page_views: 600,
          first_downloads: 90,
          redownloads: 10,
          view_rate: 0.2,
          download_rate: 0.15
        })
      ],
      by_country: [
        %{
          country: "DE",
          impressions: 5000,
          page_views: 1000,
          first_downloads: 150,
          redownloads: 5,
          view_rate: 0.2,
          download_rate: 0.15
        }
      ],
      availability: avail()
    }

    html = render_component(&Sections.funnel_section/1, funnel: funnel, locale: "de")

    assert html =~ "10.000"
    assert html =~ "2.000"
    assert html =~ "20 %"
    assert html =~ "15 %"
    assert html =~ "Seitenaufrufe geteilt durch Impressionen"
    assert html =~ "Erstdownloads geteilt durch Seitenaufrufe"
    assert html =~ "eindeutige Geräte-Impressionen"
    assert html =~ "Apple lässt Analytics-Zeilen mit weniger als 5 Nutzern weg"
    assert html =~ "Nur Zählungen."
    assert html =~ "18 %"
    assert html =~ ~s(aria-label="Funnel-Schritte")
  end

  test "funnel without analytics data explains what to do instead of showing zeros" do
    funnel = %{
      filters: @filters,
      impressions: nil,
      page_views: nil,
      first_downloads: nil,
      redownloads: nil,
      downloads: nil,
      conversion: %{
        view_rate: nil,
        download_rate: nil,
        formulas: ReviewRelay.Sales.Metrics.formulas(),
        previous: nil,
        note: nil
      },
      series: [],
      by_country: [],
      availability: avail()
    }

    html = render_component(&Sections.funnel_section/1, funnel: funnel, locale: "de")
    assert html =~ "Keine Funnel-Daten"
    assert html =~ "Ein Administrator muss sie einmalig anfordern"
    refute html =~ "sxFunnel"
  end

  test "subscriptions: counts with German event names, states of the latest day" do
    data = %{
      filters: @filters,
      events: %{
        totals: %{"Subscribe" => 12, "Renew" => 30, "Cancel" => 4},
        series: [
          %{
            date: ~D[2026-10-01],
            period_end: ~D[2026-10-01],
            counts: %{"Subscribe" => 12, "Renew" => 30, "Cancel" => 4}
          }
        ],
        by_subscription: []
      },
      states: %{
        as_of: ~D[2026-10-03],
        active_standard: 100,
        active_intro: 5,
        active_promo: nil,
        billing_retry: 2,
        grace_period: 1,
        subscribers: 108,
        series: []
      },
      availability: avail()
    }

    html = render_component(&Sections.subscriptions_section/1, data: data, locale: "de")
    assert html =~ "Neue Abos"
    assert html =~ "Verlängerungen"
    assert html =~ "Kündigungen"
    assert html =~ "Aktive Abos am 03.10.2026"
    assert html =~ "108"
    # missing state value is a dash
    assert html =~ "—"
  end

  test "reviews and revenue: release markers, correlation wording, no money for non-financial actors" do
    release = %{app_id: "a1", app_name: "Pulse", version: "2.1", platform: "ios", released_at: ~U[2026-10-02 10:00:00Z]}

    buckets = [
      bucket(~D[2026-10-01], %{
        downloads: 10,
        review_count: 2,
        avg_rating: 4.5,
        negative_reviews: 0,
        releases: [],
        proceeds: %{"EUR" => Decimal.new("5")}
      }),
      bucket(~D[2026-10-02], %{
        downloads: 12,
        review_count: 4,
        avg_rating: 3.0,
        negative_reviews: 2,
        releases: [release],
        proceeds: %{"EUR" => Decimal.new("6")}
      })
    ]

    combined = %{
      filters: @filters,
      financial?: true,
      buckets: buckets,
      totals: %{downloads: 22, review_count: 6, avg_rating: 3.5, negative_reviews: 2},
      releases: [release],
      review_availability: avail(),
      availability: avail(),
      note: ReviewRelay.Sales.Combined.note()
    }

    html = render_component(&Sections.combined_section/1, combined: combined, locale: "de", financial: false)
    assert html =~ "Ereignisse im selben Zeitraum – ein zeitlicher Zusammenhang ist kein Beleg für eine Ursache."
    assert html =~ "Pulse 2.1 (iOS)"
    assert html =~ "sxMarker"
    assert html =~ "Durchschnittliche Bewertung neuer Reviews"

    assert html =~ "Die Daten zeigen, wann eine Version in unserem Store-Abgleich erschien" or
             html =~ "Daten zeigen, wann eine Version"

    refute html =~ "Erlöse in EUR"
    refute html =~ "6,00 €"

    financial = render_component(&Sections.combined_section/1, combined: combined, locale: "de", financial: true)
    assert financial =~ "Erlöse in EUR"
  end

  test "release comparison: before/after table, confidence, caveats, never causal wording" do
    impact = %{
      release: %{version: "2.1", platform: "ios", released_at: ~U[2026-10-02 10:00:00Z], source: "app_store"},
      before: %{
        Kpis.empty(true)
        | downloads: 100,
          units_sold: 10,
          transactions: 12,
          proceeds: %{"EUR" => Decimal.new("20")}
      },
      after: %{
        Kpis.empty(true)
        | downloads: 130,
          units_sold: 12,
          transactions: nil,
          proceeds: %{"EUR" => Decimal.new("25")}
      },
      delta: %{downloads: %{abs: 30, pct: 0.3}, units_sold: %{abs: 2, pct: 0.2}, transactions: %{abs: nil, pct: nil}},
      reviews: %{before: %{count: 5, avg_rating: 4.2, negative: 0}, after: %{count: 8, avg_rating: 3.9, negative: 2}},
      ranges: %{before: {~D[2026-09-18], ~D[2026-10-01]}, after: {~D[2026-10-02], ~D[2026-10-15]}},
      window_days: 14,
      confidence: :low,
      caveats: [
        %{
          code: "rollout_unknown",
          de: "Der Zeitpunkt des Rollouts im Store ist unbekannt.",
          en: "Rollout time unknown."
        },
        %{code: "short_baseline", de: "Kurze Vergleichsbasis.", en: "Short baseline."}
      ]
    }

    html = render_component(&Sections.releases_section/1, impacts: [impact], locale: "de", financial: false)

    assert html =~ "Version 2.1"
    assert html =~ "Geringe Sicherheit"
    assert html =~ "+30 %"
    assert html =~ "Der Zeitpunkt des Rollouts im Store ist unbekannt."
    assert html =~ "Kurze Vergleichsbasis."
    assert html =~ "Sie fallen zeitlich mit einem Release zusammen; sie werden ihm nicht zugeschrieben."
    refute html =~ "verursacht"
    refute html =~ "20,00 €"

    assert render_component(&Sections.releases_section/1, impacts: [impact], locale: "de", financial: true) =~ "25,00 €"

    empty = render_component(&Sections.releases_section/1, impacts: [], locale: "de", financial: true)
    assert empty =~ "Keine Releases zum Vergleichen"
  end

  test "status card shows freshness, missing days and available report types without finance for others" do
    a = avail(%{missing_days: [~D[2026-10-02]], status: :partial})
    html = render_component(&Sections.status_card/1, availability: a, locale: "de", financial: false, can_admin: true)

    assert html =~ "Daten bis (PT)"
    assert html =~ "03.10.2026"
    assert html =~ "Teilweise vollständig"
    assert html =~ "Analytics-Berichte: nicht verfügbar"
    refute html =~ "Finanzberichte"
    assert html =~ ~s(href="/stores")

    financial =
      render_component(&Sections.status_card/1, availability: a, locale: "de", financial: true, can_admin: false)

    assert financial =~ "Finanzberichte: verfügbar"
    refute financial =~ ~s(href="/stores")
  end

  test "export menu links the filters and says what the file contains" do
    html = render_component(&Sections.export_menu/1, filters: @filters, financial: false)
    assert html =~ ~s(href="/api/sales/export?)
    assert html =~ "kind=countries"
    assert html =~ "from=2026-10-01"
    assert html =~ "Der Export enthält keine Finanzspalten."

    financial = render_component(&Sections.export_menu/1, filters: @filters, financial: true)
    assert financial =~ "je Währung exportiert"
  end

  test "definitions list lists money terms only for financial actors" do
    public = render_component(&Sections.definitions/1, financial: false)
    assert public =~ "Downloads = Erstdownloads + Re-Downloads"
    refute public =~ "Entwickleranteil"

    financial = render_component(&Sections.definitions/1, financial: true)
    assert financial =~ "Entwickleranteil × Einheiten"
    assert financial =~ "Währungen werden nie umgerechnet"
  end

  describe "insight card" do
    defp insight(overrides \\ %{}) do
      Map.merge(
        %{
          id: "i1",
          insight_key: "k",
          app_id: "a1",
          app_name: "Pulse",
          kind: "sales_drop",
          metric: "proceeds",
          severity: "warning",
          state: "open",
          period_start: ~D[2026-10-01],
          period_end: ~D[2026-10-07],
          observed_value: Decimal.new("80.5"),
          baseline_value: Decimal.new("120"),
          change_pct: -0.33,
          currency: "EUR",
          sample_size: 40,
          confidence: "medium",
          caveats: [%{code: "incomplete_days", de: "Ein Tag fehlt.", en: "One day missing."}],
          evidence: %{},
          financial: true,
          release_version: "2.1",
          ai_summary: nil,
          ai_model: nil,
          detected_at: ~U[2026-10-08 06:00:00Z],
          notified_at: nil,
          resolved_at: nil
        },
        overrides
      )
    end

    defp card(insight, opts) do
      render_component(
        &Insights.insight_card/1,
        Keyword.merge(
          [insight: insight, locale: "de", editor: true, admin: true, financial: true, ai_configured: true],
          opts
        )
      )
    end

    test "observed against baseline with confidence, caveats, evidence links and actions" do
      html = card(insight(), [])

      assert html =~ "Verkäufe gesunken"
      assert html =~ "80,50 €"
      assert html =~ "120,00 €"
      assert html =~ "−33 %"
      assert html =~ "Mittlere Sicherheit"
      assert html =~ "Ein Tag fehlt."
      assert html =~ ~s(href="/reviews?app=a1")
      assert html =~ "/sales/apps/a1"
      assert html =~ "tab=releases"
      assert html =~ ~s(phx-click="acknowledge")
      assert html =~ ~s(phx-click="resolve")
      assert html =~ ~s(phx-click="explain")
    end

    test "a money insight never shows amounts to a non-financial actor, whatever it receives" do
      html = card(insight(), financial: false)

      refute html =~ "80,50"
      refute html =~ "120,00"
      refute html =~ "−33 %"
      assert html =~ "—"
    end

    test "viewers get no action buttons; the AI button is disabled with a reason when AI is not configured" do
      viewer = card(insight(), editor: false, admin: false)
      refute viewer =~ "phx-click"

      no_ai = card(insight(), ai_configured: false)
      assert no_ai =~ "KI ist nicht eingerichtet."
      assert no_ai =~ ~r/phx-click="explain"[^>]*disabled/s or no_ai =~ ~r/disabled[^>]*phx-click="explain"/s
    end

    test "the AI explanation is labelled as AI and evidence-bound" do
      html = card(insight(%{ai_summary: "Im selben Zeitraum sanken die Erlöse.", ai_model: "gpt-x"}), [])

      assert html =~ "KI-Erklärung (erzeugt, nur auf Basis der gespeicherten Belege)"
      assert html =~ "Im selben Zeitraum sanken die Erlöse."
      assert html =~ "Modell: gpt-x"
      refute html =~ ~s(phx-click="explain")
    end

    test "count-based insights (conversion, rating) use their own units" do
      conversion =
        insight(%{
          kind: "conversion_decline",
          financial: false,
          currency: nil,
          observed_value: 0.031,
          baseline_value: 0.045,
          change_pct: -0.31
        })

      html = card(conversion, financial: false)
      assert html =~ "3,1 %"
      assert html =~ "4,5 %"

      rating =
        insight(%{
          kind: "rating_drop_after_release",
          financial: false,
          currency: nil,
          observed_value: 3.8,
          baseline_value: 4.4
        })

      assert card(rating, financial: false) =~ "3,80"
    end
  end

  describe "report detail" do
    defp report(overrides \\ %{}) do
      body = %{
        kpis: %{
          downloads: 500,
          first_downloads: 400,
          redownloads: 100,
          updates: nil,
          impressions: nil,
          page_views: nil,
          units_sold: 20,
          refund_units: 1,
          transactions: 22
        },
        previous: %{downloads: 400},
        delta: %{downloads: %{abs: 100, pct: 0.25}, units_sold: %{abs: 0, pct: 0.0}},
        top_countries: [%{country: "DE", downloads: 300, share_of_downloads: 0.6}],
        reviews: %{
          current: %{count: 10, avg_rating: 4.1, negative: 1},
          previous: %{count: 8, avg_rating: 4.3, negative: 0}
        },
        insights: [%{id: "i1", kind: "downloads_surge", severity: "info", confidence: "high", app_id: "a1"}],
        availability: avail()
      }

      Map.merge(
        %{
          id: "r1",
          kind: "weekly",
          app_id: "a1",
          app_name: "Pulse",
          period_start: ~D[2026-10-26],
          period_end: ~D[2026-11-01],
          body: body,
          finance: %{
            proceeds: %{"EUR" => Decimal.new("77.7")},
            revenue: %{"EUR" => Decimal.new("99")},
            refund_proceeds: nil,
            previous: nil,
            delta: %{proceeds: %{"EUR" => %{abs: Decimal.new("7"), pct: 0.1}}}
          },
          summary_text: "Downloads stiegen um 25 %.",
          recommendations: [
            %{code: "check_release", de: "Prüfe das Release 2.1.", en: "Check release 2.1.", evidence: %{}}
          ],
          ai_summary: nil,
          ai_model: nil,
          delivered_at: nil,
          created_at: ~U[2026-11-02 07:00:00Z]
        },
        overrides
      )
    end

    defp detail(report, opts) do
      render_component(
        &Reports.report_detail/1,
        Keyword.merge([report: report, locale: "de", financial: true, editor: true, ai_configured: true], opts)
      )
    end

    test "sections, rule-based wording and the CSV link of the period" do
      html = detail(report(), [])

      assert html =~ "Wochenbericht · 26.10.2026 – 01.11.2026 · Pulse"
      assert html =~ "Downloads stiegen um 25 %."

      assert html =~ "Automatisch aus den Zahlen unten per Regel erzeugt" or
               html =~ "Aus den Zahlen unten per Regel erzeugt, nicht von einer KI."

      assert html =~ "Prüfe das Release 2.1."
      assert html =~ "Top-Länder"
      assert html =~ "+25 %"
      assert html =~ ~s(href="/api/sales/export?)
      assert html =~ "kind=daily"
      assert html =~ "apps=a1"
      assert html =~ "/sales/insights#insight-i1"
    end

    test "the finance section exists only for financial actors, even when the report carries it" do
      assert detail(report(), financial: true) =~ "77,70 €"

      public = detail(report(), financial: false)
      refute public =~ "77,70"
      refute public =~ "Finanzen"
      assert public =~ "Finanzdaten sind nur für berechtigte Personen sichtbar."
    end

    test "with Google Play figures the money tiles are named like on the overview" do
      kpis = ReviewRelay.Sales.Kpis.empty(false) |> Map.merge(%{installs: 40, units_sold: 3})
      store = %{kpis: kpis, previous: nil, status: :ok}
      google = report(%{body: Map.put(report().body, :stores, [Map.put(store, :store, "google_play")])})

      html = detail(google, financial: true)
      assert html =~ "Erlöse (App Store)"
      assert html =~ "Kundenzahlungen, alle Stores (inkl. Steuern)"

      apple_only = detail(report(), financial: true)
      assert apple_only =~ "Kundenzahlungen (inkl. Steuern)"
      refute apple_only =~ "Erlöse (App Store)"
    end

    test "a report that has no finance data renders without that section" do
      html = detail(report(%{finance: nil}), financial: true)
      refute html =~ "report-finance"
    end
  end

  describe "payouts content" do
    test "months, regions, earnings per currency and the bank-transfer note" do
      payouts = %{
        months: [
          %{
            fiscal_month: "2026-09",
            report_available: true,
            regions: ["ZZ", "EU"],
            lines: 12,
            quantity: 340,
            earnings: %{"EUR" => Decimal.new("1500.25"), "USD" => Decimal.new("20")},
            returns: %{"EUR" => Decimal.new("-10")},
            by_app: [
              %{
                app: %{id: "a1", name: "Pulse", apple_id: nil, bundle_id: nil},
                title: "Pulse",
                quantity: 300,
                earnings: %{"EUR" => Decimal.new("1400")}
              }
            ],
            by_country: [%{country: "DE", quantity: 100, earnings: %{"EUR" => Decimal.new("500")}}]
          },
          %{
            fiscal_month: "2026-10",
            report_available: false,
            regions: [],
            lines: 0,
            quantity: nil,
            earnings: nil,
            returns: nil,
            by_app: [],
            by_country: []
          }
        ],
        availability: avail(),
        note: %{
          de: "Finanzberichte zeigen Verdienste je Apple-Geschäftsmonat, keine Banküberweisungen.",
          en: "Finance reports show earnings per Apple fiscal month, not bank payments."
        }
      }

      html = render_component(&Payouts.payout_content/1, payouts: payouts, locale: "de")

      assert html =~ "2026-09"
      assert html =~ "ZZ, EU"
      assert html =~ "1.500,25 €"
      assert html =~ "20,00 $"
      assert html =~ "−10,00 €"
      assert html =~ "noch nicht veröffentlicht"
      assert html =~ "keine Banküberweisungen"
      assert html =~ "Verdienst je App"
      refute html =~ "1.520,25"
    end
  end
end
